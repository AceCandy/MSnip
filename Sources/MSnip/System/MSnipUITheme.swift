import AppKit
import CoreGraphics
import Foundation
import MSnipCore
import QuartzCore

/// MSnip 统一双模语义设计令牌（浅色 Daylight Porcelain / 深色 Carbon Dark，随窗口 `effectiveAppearance` 实时切换）
enum MSnipUITheme {
    @inline(never)
    static func rgba(_ h: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((h >> 24) & 0xFF) / 255, green: CGFloat((h >> 16) & 0xFF) / 255,
                blue: CGFloat((h >> 8) & 0xFF) / 255, alpha: CGFloat(h & 0xFF) / 255)
    }

    /// 紧凑双模色表（浅色 Daylight Porcelain / 深色 Carbon Dark）
    private static let palette: [NSColor] = {
        let s: [UInt32] = [
            0xF5F6F9FF, 0x111317FF, //  0 canvasBg
            0xEDEFF4FF, 0x272D37FF, //  1 sidebarBg
            0xFDFDFFF7, 0x1B1F26F5, //  2 cardBg
            0xFFFFFFFF, 0x1B1F27FF, //  3 cardSolid
            0xF1F4F8FF, 0x272C36FF, //  4 subtleFill
            0x0F1C3811, 0xFFFFFF17, //  5 hoverFill
            0x0C6EF321, 0x4790FF33, //  6 activeSoftFill
            0x141F331C, 0xFFFFFF1A, //  7 borderHairline
            0x141F3829, 0xFFFFFF29, //  8 borderStrong
            0xFFFFFFFF, 0x252932FF, //  9 porcelainTop
            0xF4F7FAFF, 0x1A1D25FF, // 10 porcelainBottom
            0xFFFFFFF2, 0xFFFFFF24, // 11 porcelainSpecular
            0xFFFFFFFF, 0x11141AFF, // 12 inputWellBg
            0x141923FF, 0xF2F5FAFF, // 13 inkPrimary
            0x515B6DFF, 0xA3AFC2FF, // 14 inkSecondary
            0x798395FF, 0x7A8699FF, // 15 inkMuted
            0x172133FF, 0xEDF2F9FF, // 16 resultText
            0x0C6EF3FF, 0x4A96FFFF, // 17 accent
            0x095DD5FF, 0x3882F2FF, // 18 accentHover
            0x0D9468FF, 0x34D399FF, // 19 success
            0xD87706FF, 0xF59E0BFF, // 20 warning
            0xDC2626FF, 0xF65D61FF  // 21 danger
        ]
        return stride(from: 0, to: s.count, by: 2).map { i in
            let light = rgba(s[i]), dark = rgba(s[i + 1])
            return NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
        }
    }()

    // MARK: - Core Palette Tokens
    static var canvasBg: NSColor { palette[0] };          static var sidebarBg: NSColor { palette[1] }
    static var cardBg: NSColor { palette[2] };            static var cardSolid: NSColor { palette[3] }
    static var subtleFill: NSColor { palette[4] };        static var hoverFill: NSColor { palette[5] }
    static var activeSoftFill: NSColor { palette[6] };    static var borderHairline: NSColor { palette[7] }
    static var borderStrong: NSColor { palette[8] };      static var porcelainTop: NSColor { palette[9] }
    static var porcelainBottom: NSColor { palette[10] };  static var porcelainSpecular: NSColor { palette[11] }
    static var inputWellBg: NSColor { palette[12] };      static var inkPrimary: NSColor { palette[13] }
    static var inkSecondary: NSColor { palette[14] };     static var inkMuted: NSColor { palette[15] }
    static var resultText: NSColor { palette[16] };       static var accent: NSColor { palette[17] }
    static var accentHover: NSColor { palette[18] };      static var success: NSColor { palette[19] }
    static var warning: NSColor { palette[20] };          static var danger: NSColor { palette[21] }

    // MARK: - CoreGraphics Primitives

    /// 零模糊立体烤瓷浮层：极克制顶亮底暗微渐变 + 顶部 1px 折光内高光 + 发丝外描边（浅色清透、深色沉稳、绝不发脏）
    @inline(never)
    static func drawPorcelainBar(ctx: CGContext, bounds: CGRect, radius: CGFloat = 9.5) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let cr = min(radius, min(r.width, r.height) * 0.5)
        let path = CGPath(roundedRect: r, cornerWidth: cr, cornerHeight: cr, transform: nil)
        let flipped = NSGraphicsContext.current?.isFlipped ?? true
        let topY = flipped ? r.minY : r.maxY
        let botY = flipped ? r.maxY : r.minY

        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        if let g = CGGradient(
            colorsSpace: ColorSpaces.sRGB,
            colors: [porcelainTop.cgColor, porcelainBottom.cgColor] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(g, start: CGPoint(x: r.midX, y: topY), end: CGPoint(x: r.midX, y: botY), options: [])
        } else {
            ctx.setFillColor(cardBg.cgColor)
            ctx.fill(r)
        }
        // 顶部 1px 折光内高光（仅覆盖上半圆弧附近，营造温和的物理按键边缘反射）
        let specRect = r.insetBy(dx: 0.75, dy: 0.75)
        let specPath = CGPath(roundedRect: specRect, cornerWidth: max(1, cr - 0.75), cornerHeight: max(1, cr - 0.75), transform: nil)
        let clipTopH = min(max(3.0, cr * 0.75), r.height * 0.42)
        ctx.saveGState()
        ctx.clip(to: CGRect(x: r.minX, y: flipped ? r.minY : r.maxY - clipTopH, width: r.width, height: clipTopH))
        ctx.setStrokeColor(porcelainSpecular.cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(specPath)
        ctx.strokePath()
        ctx.restoreGState()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(borderStrong.cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// 浮层克制轻入场微动效（110ms 淡入 + 2.5pt 轻位移动画；纯 GPU 图层动画，不改变逻辑 frame、零命中延迟，尊重系统「减弱动态效果」）
    @MainActor @inline(never)
    static func animateFloatingReveal(_ view: NSView, dy: CGFloat = 2.5) {
        guard view.window != nil,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let layer = view.layer else { return }
        let timing = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        func apply(to target: CALayer) {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.0
            fade.toValue = 1.0
            fade.duration = 0.11
            fade.timingFunction = timing

            let slide = CABasicAnimation(keyPath: "transform.translation.y")
            slide.fromValue = dy
            slide.toValue = 0.0
            slide.duration = 0.11
            slide.timingFunction = timing

            target.removeAnimation(forKey: "msnipRevealFade")
            target.removeAnimation(forKey: "msnipRevealSlide")
            target.add(fade, forKey: "msnipRevealFade")
            target.add(slide, forKey: "msnipRevealSlide")
        }
        apply(to: layer)
        if let companionLayer = MSnipGlassCompanion.companionView(for: view)?.layer {
            apply(to: companionLayer)
        }
    }

    /// 设置页签与子页切换的方向性轻滑入 + 淡入微动效（纯 GPU 图层动画，不改 frame、不延迟交互，自动遵循减弱动态效果）
    static func animateTabPageEntrance(_ view: NSView, fromDirection dir: CGFloat) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let timing = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.0
        fade.toValue = 1.0
        fade.duration = 0.16
        fade.timingFunction = timing

        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = dir * 16.0
        slide.toValue = 0.0
        slide.duration = 0.19
        slide.timingFunction = timing

        layer.removeAnimation(forKey: "msnipTabFade")
        layer.removeAnimation(forKey: "msnipTabSlide")
        layer.add(fade, forKey: "msnipTabFade")
        layer.add(slide, forKey: "msnipTabSlide")
    }

    @inline(never)
    static func drawPrimaryCTA(ctx: CGContext, rect: CGRect, radius: CGFloat = 6.0, color: NSColor = accent, hovered: Bool, pressed: Bool = false) {
        let isDark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let top: NSColor
        let bot: NSColor
        if color === danger {
            top = rgba(0xE74657FF)
            bot = rgba(0xCE2F41FF)
        } else if color === accent {
            // Linear / Stripe 丝缎钴蓝微浮雕：窄明度落差、去塑料泛白，兼顾深浅模式辨识度
            top = rgba(isDark ? 0x367AF1FF : 0x256FEFFF)
            bot = rgba(isDark ? 0x2664DAFF : 0x185AD7FF)
        } else {
            top = color
            bot = color.blended(withFraction: 0.10, of: .black) ?? color
        }
        drawGradientCTA(ctx: ctx, rect: rect, radius: radius, topColor: top, bottomColor: bot, hovered: hovered, pressed: pressed)
    }

    static func drawGradientCTA(ctx: CGContext, rect: CGRect, radius: CGFloat, topColor: NSColor, bottomColor: NSColor, hovered: Bool, pressed: Bool = false) {
        let isDark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let t: NSColor
        let b: NSColor
        if pressed {
            t = bottomColor.blended(withFraction: 0.10, of: .black) ?? bottomColor
            b = topColor.blended(withFraction: 0.08, of: .black) ?? topColor
        } else if hovered {
            t = topColor.blended(withFraction: 0.07, of: .white) ?? topColor
            b = bottomColor.blended(withFraction: 0.04, of: .white) ?? bottomColor
        } else {
            t = topColor
            b = bottomColor
        }
        let cr = min(radius, min(rect.width, rect.height) * 0.5)
        let p = CGPath(roundedRect: rect, cornerWidth: cr, cornerHeight: cr, transform: nil)
        let flipped = NSGraphicsContext.current?.isFlipped ?? true
        let topY = flipped ? rect.minY : rect.maxY
        let botY = flipped ? rect.maxY : rect.minY
        let cs = ColorSpaces.sRGB

        // 1) 紧致同色接触柔影（留住工具栏底缘呼吸感，按下时收平）
        if !pressed {
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: flipped ? 0.9 : -0.9),
                blur: hovered ? 3.2 : 2.0,
                color: b.withAlphaComponent(isDark ? (hovered ? 0.40 : 0.30) : (hovered ? 0.28 : 0.20)).cgColor
            )
            ctx.setFillColor(b.cgColor)
            ctx.addPath(p)
            ctx.fillPath()
            ctx.restoreGState()
        }

        // 2) 丝缎窄落差主渐变
        ctx.saveGState()
        ctx.addPath(p)
        ctx.clip()
        if let g = CGGradient(colorsSpace: cs, colors: [t.cgColor, b.cgColor] as CFArray, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: rect.midX, y: topY), end: CGPoint(x: rect.midX, y: botY), options: [])
        }

        // 3) 连续渐变 1px 内倒角环（顶冷白微折光 → 转角自然衰减 → 底暗倒角，无硬切边）
        let innerRect = rect.insetBy(dx: 0.75, dy: 0.75)
        let innerPath = CGPath(roundedRect: innerRect, cornerWidth: max(1, cr - 0.75), cornerHeight: max(1, cr - 0.75), transform: nil)
        ctx.saveGState()
        ctx.addPath(innerPath)
        ctx.setLineWidth(1.0)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        let ringColors: [CGColor] = pressed
            ? [
                MSnipUITheme.rgba(0x0000003D).cgColor,
                MSnipUITheme.rgba(0x0000000A).cgColor,
                MSnipUITheme.rgba(0xFFFFFF1A).cgColor
            ]
            : [
                NSColor.white.withAlphaComponent(hovered ? 0.30 : 0.24).cgColor,
                NSColor.white.withAlphaComponent(hovered ? 0.08 : 0.05).cgColor,
                MSnipUITheme.rgba(0x0000002E).cgColor
            ]
        let ringLocs: [CGFloat] = pressed ? [0.0, 0.45, 1.0] : [0.0, 0.38, 1.0]
        if let ringGrad = CGGradient(colorsSpace: cs, colors: ringColors as CFArray, locations: ringLocs) {
            ctx.drawLinearGradient(ringGrad, start: CGPoint(x: rect.midX, y: topY), end: CGPoint(x: rect.midX, y: botY), options: [])
        }
        ctx.restoreGState()
        ctx.restoreGState()

        // 4) 外圈极细暗描边收口，深浅烤瓷条上边缘皆清晰利落
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(isDark ? 0.34 : 0.14).cgColor)
        ctx.setLineWidth(0.75)
        ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.375, dy: 0.375), cornerWidth: max(1, cr - 0.375), cornerHeight: max(1, cr - 0.375), transform: nil))
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// 商业级定制菜单栏矢量图标（「非对称双层取景快门 + 右上快门星点」，自带立体层叠辨识度，原生自适应 @1x/@2x 与浅/深色菜单栏）
    static func menuBarIcon(recording: Bool = false) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let ink = recording ? NSColor.labelColor : NSColor.black

            // 1) 后层左上同心圆弧取景 L 框（象征裁切与选区）
            let back = CGMutablePath()
            back.move(to: CGPoint(x: 2.2, y: 6.2))
            back.addLine(to: CGPoint(x: 2.2, y: 13.1))
            back.addArc(tangent1End: CGPoint(x: 2.2, y: 15.8), tangent2End: CGPoint(x: 4.9, y: 15.8), radius: 2.7)
            back.addLine(to: CGPoint(x: 11.6, y: 15.8))
            ctx.setStrokeColor(ink.cgColor)
            ctx.setLineWidth(1.65)
            ctx.setLineCap(.round); ctx.setLineJoin(.round)
            ctx.addPath(back); ctx.strokePath()

            // 2) 前层悬浮实心光学镜头卡片（象征截图贴图与镜头，中空圆孔在 @1x 下依旧锐利）
            let cardRect = CGRect(x: 5.4, y: 2.2, width: 10.6, height: 10.6)
            let card = CGPath(roundedRect: cardRect, cornerWidth: 3.0, cornerHeight: 3.0, transform: nil)
            let holeR: CGFloat = 2.45
            let hole = CGPath(ellipseIn: CGRect(x: cardRect.midX - holeR, y: cardRect.midY - holeR, width: holeR * 2, height: holeR * 2), transform: nil)
            ctx.setFillColor(ink.cgColor)
            ctx.addPath(card); ctx.addPath(hole)
            ctx.fillPath(using: .evenOdd)

            // 3) 右上角标志性快门星点（呼应 AppIcon 珊瑚指示灯；录屏中与镜头中心同步点亮珊瑚红）
            if recording {
                let coral = MSnipUITheme.rgba(0xFA3D59FF)
                ctx.setFillColor(coral.cgColor)
                ctx.fillEllipse(in: CGRect(x: cardRect.midX - 1.9, y: cardRect.midY - 1.9, width: 3.8, height: 3.8))
                ctx.fillEllipse(in: CGRect(x: 13.1, y: 13.4, width: 3.1, height: 3.1))
            } else {
                ctx.setFillColor(ink.cgColor)
                ctx.fillEllipse(in: CGRect(x: 13.3, y: 13.5, width: 2.7, height: 2.7))
            }
            return true
        }
        img.isTemplate = !recording
        return img
    }

    @inline(never) static func drawStatusDot(ctx: CGContext, center: CGPoint, color: NSColor, halo: Bool = false) {
        ctx.saveGState()
        if halo {
            ctx.setFillColor(color.withAlphaComponent(0.18).cgColor)
            ctx.fillEllipse(in: CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12))
        }
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7))
        ctx.restoreGState()
    }

    static func systemSymbol(_ name: String, pointSize: CGFloat = 14.0) -> NSImage? {
        if name == "msnip.longshot" {
            return longShotVectorSymbol(pointSize: pointSize)
        }
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    /// 滚动长截图定制矢量模板图标（开口向下的取景框 + 居中向上剪刀，复刻经典长截辨识度并对齐 SF Symbols 线宽）
    private static func longShotVectorSymbol(pointSize: CGFloat) -> NSImage {
        let side = max(12.0, ceil(pointSize * 1.12))
        let img = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let s = rect.width / 16.0
            let sw = max(1.2, 1.62 * s)
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(sw)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            // 1) 上半开口向下的倒 U 形滚动取景框
            let frame = CGMutablePath()
            let cr = 1.25 * s
            frame.move(to: CGPoint(x: 1.9 * s, y: 8.6 * s))
            frame.addLine(to: CGPoint(x: 1.9 * s, y: 2.0 * s + cr))
            frame.addArc(tangent1End: CGPoint(x: 1.9 * s, y: 2.0 * s), tangent2End: CGPoint(x: 1.9 * s + cr, y: 2.0 * s), radius: cr)
            frame.addLine(to: CGPoint(x: 14.1 * s - cr, y: 2.0 * s))
            frame.addArc(tangent1End: CGPoint(x: 14.1 * s, y: 2.0 * s), tangent2End: CGPoint(x: 14.1 * s, y: 2.0 * s + cr), radius: cr)
            frame.addLine(to: CGPoint(x: 14.1 * s, y: 8.6 * s))
            ctx.addPath(frame)
            ctx.strokePath()

            // 2) 下方双剪刀环
            let r = 1.95 * s
            let cy = 12.55 * s
            let lx = 4.9 * s
            let rx = 11.1 * s
            ctx.strokeEllipse(in: CGRect(x: lx - r, y: cy - r, width: r * 2, height: r * 2))
            ctx.strokeEllipse(in: CGRect(x: rx - r, y: cy - r, width: r * 2, height: r * 2))

            // 3) 向上交叉伸入取景框的双刃
            let blades = CGMutablePath()
            blades.move(to: CGPoint(x: 6.25 * s, y: 11.05 * s))
            blades.addLine(to: CGPoint(x: 10.95 * s, y: 5.55 * s))
            blades.move(to: CGPoint(x: 9.75 * s, y: 11.05 * s))
            blades.addLine(to: CGPoint(x: 5.05 * s, y: 5.55 * s))
            ctx.addPath(blades)
            ctx.strokePath()
            ctx.restoreGState()
            return true
        }
        img.isTemplate = true
        return img
    }

    @inline(never)
    static func menuSymbol(_ name: String, pt: CGFloat = 13) -> NSImage? {
        guard let base = systemSymbol(name, pointSize: pt) else { return nil }
        let cfg = NSImage.SymbolConfiguration(pointSize: pt, weight: .medium)
        let img = base.withSymbolConfiguration(cfg) ?? base
        img.isTemplate = true
        return img
    }
}

extension NSMenuItem {
    private static let setImageVisSel = Selector(("setPreferredImageVisibility:"))
    private static let setImageVisIMP: (@convention(c) (AnyObject, Selector, Int) -> Void)? = {
        guard let m = class_getInstanceMethod(NSMenuItem.self, setImageVisSel) else { return nil }
        return unsafeBitCast(method_getImplementation(m), to: (@convention(c) (AnyObject, Selector, Int) -> Void).self)
    }()

    /// 设置菜单项图标或缩略图，并在 macOS 27+ 显式声明 `preferredImageVisibility = .visible (1)`，避免 `sdk 27.0` 默认隐藏子菜单图标与位图缩略图
    func setVisibleImage(_ img: NSImage?) {
        self.image = img
        if img != nil, let fn = Self.setImageVisIMP {
            fn(self, Self.setImageVisSel, 1)
        }
    }
}

extension MSnipUITheme {

    /// 返回鼠标当前所在的显示器（多屏场景下比 `NSScreen.main` 更准确，后台 `.accessory` 应用也不偏移）
    @MainActor
    static var activeScreen: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    /// 将窗口精确置于鼠标当前所在显示器可视区域的几何正中心（解决 AppKit 原生 `center()` 垂直偏上与多屏错位问题）
    @MainActor
    static func centerOnActiveScreen(_ window: NSWindow) {
        guard let vf = activeScreen?.visibleFrame else {
            window.center()
            return
        }
        window.setFrameOrigin(NSPoint(
            x: round(vf.midX - window.frame.width * 0.5),
            y: round(vf.midY - window.frame.height * 0.5)
        ))
    }
}

/// 清爽浅色白底自定义下拉胶囊选择器（替代生硬的系统旧式 `NSPopUpButton`）
final class LightDropdownPill: NSView {
    var isBorderless = false { didSet { needsDisplay = true } }
    var items: [String] = [] { didSet { needsDisplay = true } }
    var itemSubtitles: [String] = [] { didSet { needsDisplay = true } }
    var selectedIndex: Int = 0 { didSet { needsDisplay = true } }
    var customDisplayTitle: String? { didSet { needsDisplay = true } }
    var symbolName: String? { didSet { needsDisplay = true } }
    var fontSize: CGFloat = 12 { didSet { needsDisplay = true } }
    var onSelect: ((Int) -> Void)?
    var onCustomClick: ((NSView) -> Void)?

    private var hovered = false { didSet { needsDisplay = true } }
    private var hoverToolTip: String?
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var toolTip: String? {
        get { hoverToolTip }
        set {
            hoverToolTip = newValue
            super.toolTip = nil
            if hovered { FloatingTooltipHUD.show(newValue, anchorRectInView: bounds, of: self) }
        }
    }

    init(symbol: String? = nil, items: [String] = [], selectedIndex: Int = 0) {
        self.symbolName = symbol
        self.items = items
        self.selectedIndex = selectedIndex
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea()
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        FloatingTooltipHUD.show(hoverToolTip, anchorRectInView: bounds, of: self)
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        FloatingTooltipHUD.hide(for: self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            hovered = false
            FloatingTooltipHUD.hide(for: self)
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        hovered = false
        FloatingTooltipHUD.hide(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        if let custom = onCustomClick {
            custom(self)
            return
        }
        guard !items.isEmpty else { return }
        let opts = items.enumerated().map { idx, title in
            MSnipOptionItem(
                id: "\(idx)",
                title: title,
                subtitle: itemSubtitles.indices.contains(idx) ? itemSubtitles[idx] : nil,
                isSelected: customDisplayTitle == nil && idx == selectedIndex
            )
        }
        MSnipOptionPopover.shared.showSingleSelect(
            anchoredTo: self,
            dark: ResultWindowChrome.prefersDarkAppearance,
            items: opts,
            minWidth: max(168, bounds.width)
        ) { [weak self] idx, _ in
            guard let self, self.items.indices.contains(idx) else { return }
            self.selectedIndex = idx
            self.onSelect?(idx)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let compact = bounds.height <= 23
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let cornerR: CGFloat = compact ? 5.5 : 6.5
        ctx.saveGState()
        if isBorderless {
            if hovered { ctx.fillRoundedRect(r, radius: cornerR, color: ResultTheme.activeSoftFill.cgColor) }
        } else {
            let path = CGPath(roundedRect: r, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)
            ctx.setFillColor((hovered ? ResultTheme.subtleFill : ResultTheme.cardSolid).cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor((hovered ? ResultTheme.accent.withAlphaComponent(0.45) : ResultTheme.borderStrong).cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(path)
            ctx.strokePath()
        }

        var leftX: CGFloat = isBorderless ? 10 : (compact ? 7 : 9)
        if let sym = symbolName {
            let symPt: CGFloat = compact ? 10.5 : 12.0
            let w = max(compact ? 12 : 14, GeekTheme.symbolEntry(sym, pointSize: symPt, weight: .medium)?.pointSize.width ?? (compact ? 12 : 14))
            GeekTheme.drawSymbol(sym, pointSize: symPt, weight: .medium, in: CGRect(x: leftX, y: 0, width: w, height: bounds.height), alpha: 0.92, tint: ResultTheme.accent)
            leftX += w + (compact ? 4 : 5)
        }

        let currentTitle = customDisplayTitle ?? (items.indices.contains(selectedIndex) ? items[selectedIndex] : L("未选择"))
        let rightPad: CGFloat = compact ? 17 : 20
        let textMaxW = max(24, bounds.width - leftX - rightPad)
        GeekTheme.drawText(
            currentTitle,
            in: CGRect(x: leftX, y: 0, width: textMaxW, height: bounds.height),
            font: .systemFont(ofSize: fontSize, weight: .medium),
            color: ResultTheme.inkPrimary
        )

        ToolbarView.drawSmallChevron(ctx: ctx, x: bounds.width - (compact ? 8.5 : 10), centerY: bounds.midY, active: hovered)
        ctx.restoreGState()
    }
}

// MARK: - 全局亮暗外观协调器

extension Notification.Name {
    /// 全局外观（明亮 / 暗黑 / 跟随系统）变更通知，所有打开窗口实时同步
    static let msnipAppearanceDidChange = Notification.Name("top.xy.msnip.appearanceDidChange")
}

/// 全局唯一外观协调器：
/// - 统一托管 `GeekTheme.currentMode` 与 `ResultWindowChrome.prefersDarkAppearance`；
/// - 自动监听 `NSApp.effectiveAppearance`，确保 `.system` 模式下随 macOS 日夜切换实时刷新全部窗口与通知卡片。
@MainActor
final class AppAppearanceCoordinator {
    static let shared = AppAppearanceCoordinator()

    private var onPersistMode: ((AppAppearanceMode) -> Void)?
    private var onPersistSurfaceStyle: ((AppSurfaceStyle) -> Void)?
    private var appAppearanceObs: NSKeyValueObservation?
    nonisolated(unsafe) private var axDisplayObserver: NSObjectProtocol?
    private var lastResolvedDark: Bool = false
    private var lastResolvedGlass: Bool = false

    private init() {}

    func start(
        initialMode: AppAppearanceMode,
        initialSurfaceStyle: AppSurfaceStyle = .classic,
        onPersist: @escaping (AppAppearanceMode) -> Void,
        onPersistSurfaceStyle: ((AppSurfaceStyle) -> Void)? = nil
    ) {
        self.onPersistMode = onPersist
        self.onPersistSurfaceStyle = onPersistSurfaceStyle
        GeekTheme.currentMode = initialMode
        GeekTheme.currentSurfaceStyle = initialSurfaceStyle
        let dark = GeekTheme.isDark
        ResultWindowChrome.prefersDarkAppearance = dark
        lastResolvedDark = dark
        lastResolvedGlass = GeekTheme.usesGlassSurface

        if appAppearanceObs == nil {
            appAppearanceObs = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.handleSystemAppearanceChanged() }
            }
        }
        if axDisplayObserver == nil {
            axDisplayObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.handleAccessibilityDisplayChanged() }
            }
        }
    }

    @discardableResult
    func setMode(_ mode: AppAppearanceMode, persist: Bool) -> Bool {
        let modeChanged = (GeekTheme.currentMode != mode)
        GeekTheme.currentMode = mode
        let dark = GeekTheme.isDark
        let resolvedChanged = (dark != lastResolvedDark)
        ResultWindowChrome.prefersDarkAppearance = dark
        lastResolvedDark = dark
        if persist { onPersistMode?(mode) }
        if modeChanged || resolvedChanged {
            broadcastChange()
            return true
        }
        return false
    }

    @discardableResult
    func setSurfaceStyle(_ style: AppSurfaceStyle, persist: Bool) -> Bool {
        let styleChanged = (GeekTheme.currentSurfaceStyle != style)
        GeekTheme.currentSurfaceStyle = style
        let glassNow = GeekTheme.usesGlassSurface
        let resolvedChanged = (glassNow != lastResolvedGlass)
        lastResolvedGlass = glassNow
        if persist { onPersistSurfaceStyle?(style) }
        if styleChanged || resolvedChanged {
            broadcastChange()
            return true
        }
        return false
    }

    func toggleDarkLight() {
        setMode(GeekTheme.isDark ? .light : .dark, persist: true)
    }

    private func handleSystemAppearanceChanged() {
        guard GeekTheme.currentMode == .system else { return }
        let dark = GeekTheme.isDark
        guard dark != lastResolvedDark else { return }
        lastResolvedDark = dark
        ResultWindowChrome.prefersDarkAppearance = dark
        broadcastChange()
    }

    private func handleAccessibilityDisplayChanged() {
        GeekTheme.syncEffectiveGlassFlag()
        let glassNow = GeekTheme.usesGlassSurface
        guard glassNow != lastResolvedGlass else { return }
        lastResolvedGlass = glassNow
        broadcastChange()
    }

    private static let floatingPanelID = NSUserInterfaceItemIdentifier("MSnip.GeekThemedFloatingPanel")

    @MainActor @inline(never)
    static func bindFloatingPanelAppearance(_ panel: NSWindow) {
        panel.identifier = floatingPanelID
        panel.appearance = GeekTheme.windowAppearance
    }

    private func broadcastChange() {
        ToastHUD.refreshAppearanceIfVisible()
        let targetApp = GeekTheme.windowAppearance
        for win in NSApp.windows where win.identifier == Self.floatingPanelID {
            win.appearance = targetApp
            if let root = win.contentView { ResultWindowChrome.invalidateSubtree(root) }
        }
        NotificationCenter.default.post(name: .msnipAppearanceDidChange, object: nil)
    }
}

// MARK: - 公共绘图与视图样板收束（消除各模块重复的圆角路径、追踪区与标签创建代码）

extension CGContext {
    @inline(never)
    func fillRoundedRect(_ rect: CGRect, radius: CGFloat, color: CGColor) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        setFillColor(color); addPath(path); fillPath()
    }

    @inline(never)
    func strokeRoundedRect(_ rect: CGRect, radius: CGFloat, color: CGColor, lineWidth: CGFloat = 1.0) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        setStrokeColor(color); setLineWidth(lineWidth); addPath(path); strokePath()
    }

    @inline(never)
    func drawRoundedRect(_ rect: CGRect, radius: CGFloat, fill: CGColor?, stroke: CGColor?, lineWidth: CGFloat = 1.0) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if let fill { setFillColor(fill); addPath(path); fillPath() }
        if let stroke { setStrokeColor(stroke); setLineWidth(lineWidth); addPath(path); strokePath() }
    }
}

extension NSView {
    /// 替换全视图范围的鼠标追踪区，避免各自定义控件重复编写 `updateTrackingAreas` 样板
    @inline(never)
    func refreshBoundsTrackingArea(mouseMoved: Bool = false) {
        refreshBoundsTrackingArea(options: mouseMoved
            ? [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect]
            : [.mouseEnteredAndExited, .activeAlways, .inVisibleRect])
    }

    @inline(never)
    func refreshBoundsTrackingArea(options: NSTrackingArea.Options) {
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil))
    }

    @inline(never)
    func styleRoundedLayer(radius: CGFloat, fill: CGColor? = nil, border: CGColor? = nil, borderWidth: CGFloat = 1.0) {
        wantsLayer = true
        guard let l = layer else { return }
        l.cornerRadius = radius
        l.cornerCurve = .continuous
        if let fill { l.backgroundColor = fill }
        if let border { l.borderColor = border; l.borderWidth = borderWidth }
    }
}

extension NSScrollView {
    @inline(never)
    func configureOverlayScroll(vertical: Bool = true, horizontalElasticity: NSScrollView.Elasticity = .none) {
        drawsBackground = false; borderType = .noBorder
        if vertical, !(verticalScroller is MSnipSlimScroller) { verticalScroller = MSnipSlimScroller() }
        hasVerticalScroller = vertical; hasHorizontalScroller = false
        autohidesScrollers = true; scrollerStyle = .overlay
        horizontalScrollElasticity = horizontalElasticity
    }
}

extension NSTextView {
    @MainActor @inline(never)
    func configurePlainEditor(
        minHeight: CGFloat = 0, editable: Bool = true, font: NSFont, textColor: NSColor,
        inset: NSSize, lineFragmentPadding: CGFloat? = 5, lineSpacing: CGFloat? = nil
    ) {
        if minHeight > 0 { minSize = NSSize(width: 0, height: minHeight) }
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        isVerticallyResizable = true; isHorizontallyResizable = false; autoresizingMask = [.width]
        textContainer?.widthTracksTextView = true
        if let pad = lineFragmentPadding { textContainer?.lineFragmentPadding = pad }
        drawsBackground = false; isEditable = editable; isSelectable = true; isRichText = false
        if editable { allowsUndo = true; insertionPointColor = ResultTheme.accent }
        self.font = font; self.textColor = textColor; textContainerInset = inset
        if let ls = lineSpacing {
            let para = NSMutableParagraphStyle(); para.lineSpacing = ls
            defaultParagraphStyle = para
            if editable { typingAttributes = [.font: font, .foregroundColor: textColor, .paragraphStyle: para] }
        }
    }
}

extension NSMenu {
    @MainActor @discardableResult @inline(never)
    func addActionItem(
        _ title: String, symbol: String? = nil, target: AnyObject? = nil, action: Selector? = nil,
        key: String = "", mods: NSEvent.ModifierFlags? = nil, tag: Int = 0, toolTip: String? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if let mods { item.keyEquivalentModifierMask = mods }
        if let symbol { item.setVisibleImage(MSnipUITheme.menuSymbol(symbol)) }
        if action != nil { item.target = target }
        item.tag = tag; item.toolTip = toolTip
        addItem(item)
        return item
    }
}

extension NSTextField {
    @MainActor @inline(never)
    static func msnipLabel(
        _ text: String = "", size: CGFloat, weight: NSFont.Weight = .regular,
        color: NSColor, align: NSTextAlignment? = nil,
        mono: Bool = false, truncate: NSLineBreakMode? = nil
    ) -> NSTextField {
        let f = NSTextField(labelWithString: text)
        f.font = mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        f.textColor = color
        if let align { f.alignment = align }
        if let truncate { f.lineBreakMode = truncate }
        return f
    }
}

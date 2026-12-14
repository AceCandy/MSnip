#if DEBUG
import AppKit
import MSnipCore

extension DebugSettingsSnapshot {
    /// 实际面板接收拖动事件。窗口不显示，不向其他应用投递输入。
    @MainActor static func auditLongShotSelection() -> [String] {
        checkSelection(finishWhileDragging: false) + checkSelection(finishWhileDragging: true)
    }

    @MainActor private static func checkSelection(finishWhileDragging: Bool) -> [String] {
        guard let screen = NSScreen.main else { return ["Missing display for selection audit"] }
        let rect = CGRect(x: 120, y: 120, width: 220, height: 160)
        guard let ctx = CGContext(data: nil, width: 1000, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return ["Missing long screenshot selection image"] }
        ctx.setFillColor(gray: 0.8, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 1000, height: 800))
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 672, width: 96, height: 128))
        let session = LongShotSession(snapshot: ctx.makeImage())
        session.scaleFactor = 2
        session.targetScreen = screen
        session.captureLocalRect = rect
        session.setupPanels(pinHint: "P")
        defer { session.cancel() }
        guard let panel = session.borderPanel, let view = session.borderView, view.editor != nil, panel.ignoresMouseEvents else {
            return ["Long screenshot selection cannot be adjusted before scrolling"]
        }
        func send(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) {
            let point = panel.convertPoint(fromScreen: CGPoint(x: screen.frame.minX + x, y: screen.frame.maxY - y))
            guard let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            switch type {
            case .leftMouseDown: view.mouseDown(with: e)
            case .leftMouseDragged: view.mouseDragged(with: e)
            default: view.mouseUp(with: e)
            }
        }
        send(.leftMouseDown, x: 200, y: 200)
        send(.leftMouseDragged, x: 245, y: 180)
        send(.leftMouseUp, x: 245, y: 180)
        guard session.captureLocalRect == CGRect(x: 165, y: 100, width: 220, height: 160) else {
            return ["Dragging the long screenshot interior must move the selection"]
        }
        // 每次都从刚松开的新位置继续，四边四角各一次，再核对最小尺寸和屏幕边界。
        let cases: [(CGFloat, CGFloat, CGFloat, CGFloat, CGRect)] = [
            (165, 100, 150,  80, CGRect(x: 150, y:  80, width: 235, height: 180)),
            (268,  80, 268,  90, CGRect(x: 150, y:  90, width: 235, height: 170)),
            (385,  90, 400, 100, CGRect(x: 150, y: 100, width: 250, height: 160)),
            (400, 180, 380, 185, CGRect(x: 150, y: 100, width: 230, height: 160)),
            (380, 260, 355, 285, CGRect(x: 150, y: 100, width: 205, height: 185)),
            (252, 285, 260, 300, CGRect(x: 150, y: 100, width: 205, height: 200)),
            (150, 300, 130, 310, CGRect(x: 130, y: 100, width: 225, height: 210)),
            (130, 205, 145, 220, CGRect(x: 145, y: 100, width: 210, height: 210)),
            (190, 100, 190, 500, CGRect(x: 145, y: 246, width: 210, height:  64)),
            (145, 278, 550, 270, CGRect(x: 307, y: 246, width:  48, height:  64)),
            (326, 277, -10, -20, CGRect(x:   0, y:   0, width:  48, height:  64))
        ]
        for (x, y, u, v, expected) in cases {
            send(.leftMouseDown, x: x, y: y)
            send(.leftMouseDragged, x: u, y: v)
            let pixels = session.previewView?.pixelSize
            guard pixels?.width == Int(expected.width * 2), pixels?.height == Int(expected.height * 2) else {
                return ["Long screenshot preview still shows the old selection during resizing"]
            }
            if finishWhileDragging && expected.origin == .zero { break }
            send(.leftMouseUp, x: u, y: v)
            guard session.captureLocalRect == expected else {
                return ["Long screenshot drag at \(x), \(y) expected \(expected), got \(session.captureLocalRect)"]
            }
        }
        let selectedOrigin = view.convert(view.captureRect.origin, to: nil)
        guard panel.convertPoint(toScreen: selectedOrigin) == CGPoint(x: screen.frame.minX, y: screen.frame.maxY) else {
            return ["The selection frame and its capture disagree at the top of the screen"]
        }
        if !finishWhileDragging {
            session.handleControlAction(.toggleAxis)
            func wheel(_ dx: Int32, _ dy: Int32, x: CGFloat = 25) -> NSEvent? {
                let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)
                event?.location = CGPoint(x: screen.frame.minX + x, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.frame.maxY + 25)
                return event.flatMap(NSEvent.init(cgEvent:))
            }
            guard let vertical = wheel(0, -12), let outside = wheel(-12, 0, x: 300), let horizontal = wheel(-12, 0) else {
                return ["Missing wheel fixture"]
            }
            view.scrollWheel(with: vertical)
            view.scrollWheel(with: outside)
            guard view.editor != nil, session.previewView?.axis == .horizontal else {
                return ["Off-axis or outside scrolling should preserve adjustment"]
            }
            view.scrollWheel(with: horizontal)
            send(.leftMouseDown, x: 26, y: 25)
            send(.leftMouseDragged, x: 54, y: 86)
            send(.leftMouseUp, x: 54, y: 86)
            guard panel.ignoresMouseEvents, session.captureLocalRect == CGRect(x: 0, y: 0, width: 48, height: 64) else {
                return ["First scroll must lock the final selection and pass input through"]
            }
        }
        var image: CGImage?
        session.onComplete = { if case .copied(let result, _) = $0 { image = result } }
        session.handleControlAction(.finishCopy)
        let deadline = Date().addingTimeInterval(1)
        while image == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        guard let image, image.width == 96, image.height == 128, PixelSampler(cgImage: image).sampleRGB(px: 95, py: 127).0 == 0 else {
            return ["Incorrect Retina selection at export, mouse still down = \(finishWhileDragging)"]
        }
        return []
    }
}
#endif

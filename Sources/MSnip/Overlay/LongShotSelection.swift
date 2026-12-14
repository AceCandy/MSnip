import AppKit
import MSnipCore

/// 取景框会随拖动一起移动。起点和增量都在同一块屏幕的左上角坐标系内计算。
extension LongShotBorderView {
    override var mouseDownCanMoveWindow: Bool { false }

    private func handle(at p: CGPoint, in rect: CGRect) -> ResizeHandle? {
        if let handle = Geometry.hitHandle(at: p, in: rect) { return handle }
        guard rect.insetBy(dx: -5, dy: -5).contains(p) else { return nil }
        if abs(p.x - rect.minX) <= 5 { return .left }
        if abs(p.x - rect.maxX) <= 5 { return .right }
        if abs(p.y - rect.minY) <= 5 { return .top }
        if abs(p.y - rect.maxY) <= 5 { return .bottom }
        return nil
    }

    /// 取景框一直让滚轮直达页面。只有编辑阶段、已授权时，才接管从框内开始的左键拖动。
    func beginEditing(canIntercept: Bool = AXIsProcessTrusted()) {
        let mask = [CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        if canIntercept, let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                let view = Unmanaged<LongShotBorderView>.fromOpaque(info).takeUnretainedValue()
                let used = MainActor.assumeIsolated { () -> Bool in
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        if let tap = view.mouseTap { CGEvent.tapEnable(tap: tap, enable: true) }
                        return false
                    }
                    return view.window?.isVisible == true &&
                        view.edit(type, at: event.unflippedLocation, shift: event.flags.contains(.maskShift))
                }
                return used ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(nil, tap, 0) {
            mouseTap = tap
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
        } else {
            // 不申请辅助功能。只在指向边缘或标题时让面板接收拖动，正文保持穿透。
            window?.acceptsMouseMovedEvents = true
            hoverMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in self?.updateHitArea() }
            updateHitArea()
        }
    }

    func endEditingSelection() {
        if let mouseTap { CFMachPortInvalidate(mouseTap); self.mouseTap = nil }
        if let hoverMonitor { NSEvent.removeMonitor(hoverMonitor); self.hoverMonitor = nil }
        editor = nil
        drag = nil
        window?.ignoresMouseEvents = true
        window?.acceptsMouseMovedEvents = false
        needsDisplay = true
    }

    private func updateHitArea() {
        guard let window, editor != nil, drag == nil else { return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let h = handle(at: p, in: captureRect)
        let accepts = h != nil || statusPillContains(NSEvent.mouseLocation)
        if window.ignoresMouseEvents == accepts {
            window.ignoresMouseEvents = !accepts
            if accepts { window.styleMask.remove(.resizable) }
        }
        if accepts { (h.map(OverlayCursorKind.forSelectionHandle) ?? .openHand).apply() }
    }

    override func mouseMoved(with event: NSEvent) { updateHitArea() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { editor != nil }

    override func mouseDown(with event: NSEvent) { route(.leftMouseDown, event) }
    override func mouseDragged(with event: NSEvent) { route(.leftMouseDragged, event) }
    override func mouseUp(with event: NSEvent) { route(.leftMouseUp, event) }

    private func route(_ type: CGEventType, _ event: NSEvent) {
        guard let window else { return }
        _ = edit(type, at: window.convertPoint(toScreen: event.locationInWindow), shift: event.modifierFlags.contains(.shift))
    }

    private func edit(_ type: CGEventType, at point: CGPoint, shift: Bool) -> Bool {
        guard let editor, let screen = editor.targetScreen else { return false }
        let p = CGPoint(x: point.x - screen.frame.minX, y: screen.frame.maxY - point.y)
        if type == .leftMouseDown {
            let box = editor.captureLocalRect
            guard editor.controlPanel?.frame.contains(point) != true,
                  box.insetBy(dx: -5, dy: -5).contains(p) || statusPillContains(point) else { return false }
            drag = (p, box, handle(at: p, in: box))
            return true
        }
        guard let drag, type == .leftMouseDragged || type == .leftMouseUp else { return false }
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        var delta = CGPoint(x: round(p.x - drag.start.x), y: round(p.y - drag.start.y))
        let box = drag.rect, rect: CGRect
        if let handle = drag.handle {
            // 先限制手柄位置，缩到最小尺寸时对边不动。
            let anchor = handle.point(in: box)
            delta.x = anchor.x == box.minX ? min(delta.x, box.width - 48) : max(delta.x, 48 - box.width)
            delta.y = anchor.y == box.minY ? min(delta.y, box.height - 64) : max(delta.y, 64 - box.height)
            rect = handle.resizedRect(from: box, delta: delta, preserveAspect: shift).integral.intersection(bounds)
        } else {
            rect = Geometry.clampRect(box.offsetBy(dx: delta.x, dy: delta.y), within: bounds)
        }
        if rect != editor.captureLocalRect {
            editor.captureLocalRect = rect
            editor.layoutSelection()
        }
        if type == .leftMouseUp {
            self.drag = nil
            if box != rect { editor.selectionChanged() }
            if mouseTap == nil { updateHitArea() }
        }
        return true
    }

    override func scrollWheel(with event: NSEvent) {
        editor?.handleWheel(event)
    }
}

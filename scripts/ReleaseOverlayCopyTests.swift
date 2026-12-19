import AppKit
import Carbon
import MSnipCore

/// 离屏走真实的选区和按键路由。只使用生成的底图，不发全局按键，不写系统剪贴板。
@MainActor
enum ReleaseOverlayCopyTests {
    private static func check(_ result: Bool, _ message: String) {
        if !result { fputs("❌ 截图回归失败：\(message)\n", stderr); exit(1) }
    }

    static func run() {
        guard let screen = NSScreen.main else { fatalError("缺少测试屏幕") }
        let height = screen.frame.height
        let image = CGContext(data: nil, width: Int(screen.frame.width), height: Int(height),
                              bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        var hardwareCommandDown = false
        let view = OverlayView(
            snapshot: ScreenSnapshot(screen: screen, displayID: 0, cgImage: image),
            regionDetector: RegionDetector(windows: [], chrome: .empty, primaryScreenHeight: height),
            initialColorIndex: 0, initialLineWidth: 2, colorCopyFormat: .hex,
            showShortcutTips: false, lastHistorySelection: nil, pinHint: "",
            hardwareCommandDown: { hardwareCommandDown }
        )
        view.autoSnapEnabled = false
        var copied: [CGRect] = []
        var copiedWithPath = false
        view.onFinishCopy = { _, _, rect in copied.append(rect) }
        view.onFinishCopyWithPath = { _, _, _ in copiedWithPath = true }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ time: TimeInterval) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: view.convert(CGPoint(x: x, y: y), to: nil),
                               modifierFlags: [], timestamp: time, windowNumber: 0, context: nil,
                               eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func keyDown(_ code: Int, flags: CGEventFlags, at time: TimeInterval, source: Int64, privateSource: Bool = false) -> NSEvent {
            let src = privateSource ? CGEventSource(stateID: .privateState) : nil
            let key = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(code), keyDown: true)!
            key.flags = flags
            key.timestamp = UInt64(time * 1_000_000_000)
            key.setIntegerValueField(.eventSourceUnixProcessID, value: source)
            return NSEvent(cgEvent: key)!
        }
        func flagsChanged(_ code: Int, flags: CGEventFlags, at time: TimeInterval, source: Int64) -> NSEvent {
            let ev = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: flags.contains(.maskCommand))!
            ev.type = .flagsChanged
            ev.flags = flags
            ev.timestamp = UInt64(time * 1_000_000_000)
            ev.setIntegerValueField(.eventSourceUnixProcessID, value: source)
            return NSEvent(cgEvent: ev)!
        }
        func copy(at time: TimeInterval, source: Int64, privateSource: Bool = false) -> NSEvent {
            keyDown(kVK_ANSI_C, flags: .maskCommand, at: time, source: source, privateSource: privateSource)
        }
        func drag(_ x: CGFloat, _ y: CGFloat, to newX: CGFloat, _ newY: CGFloat, ending time: TimeInterval) {
            view.mouseDown(with: mouse(.leftMouseDown, x, y, time - 0.2))
            view.mouseDragged(with: mouse(.leftMouseDragged, newX, newY, time - 0.1))
            view.mouseUp(with: mouse(.leftMouseUp, newX, newY, time))
        }
        drag(100, 100, to: 380, 300, ending: 10)
        let rect = CGRect(x: 100, y: 100, width: 280, height: 200)
        check(view.selection == rect && copied.isEmpty, "拖拽结束应保留选区")
        let external = Int64(getpid()) + 1
        check(view.performKeyEquivalent(with: copy(at: 10.008, source: external)), "应消费外部复制事件，避免继续传递")
        check(copied.isEmpty && view.selection == rect, "松手 8ms 后的外部复制不应结束截图")
        drag(220, 180, to: 240, 190, ending: 11)
        view.keyDown(with: copy(at: 11.035, source: external))
        check(copied.isEmpty && view.selection == rect.offsetBy(dx: 20, dy: 10), "移动选区后收到外部复制仍能继续调整")
        drag(400, 310, to: 430, 330, ending: 12)
        let resized = CGRect(x: 120, y: 110, width: 310, height: 220)
        view.keyDown(with: copy(at: 12.249, source: external))
        check(copied.isEmpty && view.selection == resized, "缩放选区后应以最近一次松手为准")
        view.keyDown(with: copy(at: 12.25, source: external))
        check(copied == [resized], "到 250ms 时必须恢复普通复制")
        copied.removeAll()

        drag(200, 190, to: 210, 200, ending: 13)
        let moved = resized.offsetBy(dx: 10, dy: 10)
        view.keyDown(with: copy(at: 13.001, source: 0))
        check(copied == [moved], "来源未知或系统键盘输入应允许立即复制")
        view.mouseDown(with: mouse(.leftMouseDown, 210, 200, 13.02))
        view.mouseUp(with: mouse(.leftMouseUp, 210, 200, 13.03))
        view.keyDown(with: copy(at: 13.04, source: external))
        check(copied == [moved, moved], "单击选区不能沿用上一次拖拽的保护时间")
        copied.removeAll()
        drag(210, 200, to: 200, 190, ending: ProcessInfo.processInfo.systemUptime)
        view.keyDown(with: copy(at: 0, source: external))
        check(copied.isEmpty && view.selection == resized, "未设置时间戳的合成事件也应按收到的时间判断")
        view.mouseDown(with: mouse(.leftMouseDown, 200, 190, 14.8))
        view.mouseDragged(with: mouse(.leftMouseDragged, 230, 210, 14.9))
        view.mouseDragged(with: mouse(.leftMouseDragged, 200, 190, 14.95))
        view.mouseUp(with: mouse(.leftMouseUp, 200, 190, 15))
        view.keyDown(with: copy(at: 15.01, source: external))
        check(copied.isEmpty && view.selection == resized, "拖动后回到原位也应拦截划词复制")
        hardwareCommandDown = true
        check(view.performKeyEquivalent(with: copy(at: 15.015, source: external)) && copied == [resized],
              "实际按住 ⌘ 时，即使按键由第三方工具转发也应该立即复制")
        hardwareCommandDown = false
        copied.removeAll()
        view.keyDown(with: copy(at: 15.02, source: Int64(getpid())))
        check(copied == [resized], "本进程发出的复制不应被拦截")
        copied.removeAll()
        view.keyDown(with: keyDown(kVK_ANSI_C, flags: [.maskCommand, .maskShift], at: 15.03, source: external))
        check(copiedWithPath && copied.isEmpty, "⌘⇧C 应继续复制并附带路径")
        view.keyDown(with: keyDown(kVK_Return, flags: [], at: 15.04, source: external))
        check(copied == [resized], "回车仍可完成截图")
        view.handleToolbarAction(.confirmCopy)
        check(copied == [resized, resized], "工具栏复制仍可完成截图")
        view.keyDown(with: keyDown(kVK_ANSI_C, flags: [], at: 15.045, source: external))
        check(copied.count == 3 && copied.last == resized, "不带 ⌘ 的单键复制不受影响")
        copied.removeAll()
        for i in 0..<2 {
            let time = 15.05 + Double(i) * 0.08
            view.mouseDown(with: mouse(.leftMouseDown, 210, 200, time))
            view.mouseUp(with: mouse(.leftMouseUp, 210, 200, time + 0.02))
            check(copied.count == i, "单击不复制，双击仍能完成截图")
        }
        copied.removeAll()
        view.beginTextEditing(at: CGPoint(x: 230, y: 210))
        view.keyDown(with: copy(at: 16, source: external))
        check(copied.isEmpty && view.isEditingText, "编辑文字时复制不应结束截图")
        view.cancelTextEditing()

        // 私有事件源与未按物理 ⌘ 的外部合成 ⌘C 均应拦截；物理 ⌘ 按住时，同 PID 改键工具转发的 flagsChanged + ⌘C 必须放行
        drag(210, 200, to: 220, 210, ending: 17)
        check(view.performKeyEquivalent(with: copy(at: 17.04, source: external, privateSource: true)) && copied.isEmpty,
              "私有事件源的外部合成 ⌘C 应被拦截")
        hardwareCommandDown = false
        view.flagsChanged(with: flagsChanged(kVK_Command, flags: .maskCommand, at: 17.05, source: external))
        check(view.performKeyEquivalent(with: copy(at: 17.06, source: external)) && copied.isEmpty,
              "未按下物理 ⌘ 时，外部工具合成按下 ⌘ 后紧跟 ⌘C 应被拦截")
        view.flagsChanged(with: flagsChanged(kVK_Command, flags: [], at: 17.07, source: external))
        hardwareCommandDown = true
        view.flagsChanged(with: flagsChanged(kVK_Command, flags: .maskCommand, at: 17.08, source: external))
        check(view.performKeyEquivalent(with: copy(at: 17.09, source: external)) && copied.count == 1,
              "物理 ⌘ 按住时，同 PID 改键工具转发的 flagsChanged 与 ⌘C 应立即放行")
        view.flagsChanged(with: flagsChanged(kVK_Command, flags: [], at: 17.10, source: external))
        hardwareCommandDown = false
        copied.removeAll()

        // 标注绘制、移动、缩放与擦除拖拽后均应屏蔽外部 ⌘C，且不得误复制选中标注
        view.selection = CGRect(x: 100, y: 100, width: 320, height: 220)
        view.activeTool = .rect
        drag(140, 140, to: 240, 200, ending: 18)
        check(view.doc.objects.count == 1 && view.selectedObjectIndex == 0, "矩形标注应已创建并选中")
        view.copiedAnnotation = nil
        check(view.performKeyEquivalent(with: copy(at: 18.04, source: external)) && copied.isEmpty && view.copiedAnnotation == nil,
              "绘制标注松手后的外部 ⌘C 不应退出截图或复制标注")

        view.activeTool = nil
        drag(140, 170, to: 165, 185, ending: 19)
        check(view.selectedObjectIndex == 0, "拖拽已有标注应保持选中态")
        check(view.performKeyEquivalent(with: copy(at: 19.04, source: external)) && copied.isEmpty && view.copiedAnnotation == nil,
              "移动标注松手后的外部 ⌘C 不应误复制标注图形")
        check(view.performKeyEquivalent(with: copy(at: 19.05, source: 0)) && copied.isEmpty && view.copiedAnnotation != nil,
              "选中标注时手动按 ⌘C 应正常复制标注图形")
        view.copiedAnnotation = nil

        if let handlePt = view.doc.objects[0].editableHandles().first?.point {
            drag(handlePt.x, handlePt.y, to: handlePt.x + 15, handlePt.y + 10, ending: 20)
            check(view.performKeyEquivalent(with: copy(at: 20.04, source: external)) && copied.isEmpty && view.copiedAnnotation == nil,
                  "缩放标注松手后的外部 ⌘C 不应误复制标注或退出截图")
        }

        view.activeTool = .eraser
        drag(150, 150, to: 260, 220, ending: 21)
        check(view.performKeyEquivalent(with: copy(at: 21.04, source: external)) && copied.isEmpty,
              "橡皮擦拖拽松手后的外部 ⌘C 应被拦截")
        view.activeTool = nil

        // 拖拽中途按 Esc 取消后再松开左键，仍应拦截随后的外部 ⌘C
        view.mouseDown(with: mouse(.leftMouseDown, 150, 150, 22.0))
        view.mouseDragged(with: mouse(.leftMouseDragged, 210, 190, 22.05))
        view.keyDown(with: keyDown(kVK_Escape, flags: [], at: 22.08, source: 0))
        view.mouseUp(with: mouse(.leftMouseUp, 210, 190, 22.1))
        check(view.performKeyEquivalent(with: copy(at: 22.14, source: external)) && copied.isEmpty,
              "拖拽中途 Esc 取消后再松手，外部 ⌘C 仍应被拦截")

        // 经 OverlayWindow.sendEvent 派发的子视图（工具栏抓手等）拖拽松手后同样受保护
        let hostWindow = OverlayWindow(screen: screen, contentView: view)
        let gripInView = CGPoint(x: view.toolbar.frame.minX + 6, y: view.toolbar.frame.midY)
        func winMouse(_ type: NSEvent.EventType, _ pt: CGPoint, _ time: TimeInterval) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: view.convert(pt, to: nil),
                               modifierFlags: [], timestamp: time, windowNumber: hostWindow.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        hostWindow.sendEvent(winMouse(.leftMouseDown, gripInView, 23.0))
        hostWindow.sendEvent(winMouse(.leftMouseDragged, CGPoint(x: gripInView.x + 24, y: gripInView.y + 8), 23.05))
        hostWindow.sendEvent(winMouse(.leftMouseUp, CGPoint(x: gripInView.x + 24, y: gripInView.y + 8), 23.1))
        check(view.performKeyEquivalent(with: copy(at: 23.14, source: external)) && copied.isEmpty,
              "拖动覆盖层子视图松手后的外部 ⌘C 应被拦截")
        check(view.performKeyEquivalent(with: copy(at: 23.15, source: 0)) && copied.count == 1,
              "拖动覆盖层子视图松手后手动按 ⌘C 应正常导出")
        hostWindow.contentView = nil

        view.barcodeScanTask?.cancel()
        view.clearSessionCallbacks()
        print("  ✓ 区域截图拖拽后的外部复制保护")
    }
}

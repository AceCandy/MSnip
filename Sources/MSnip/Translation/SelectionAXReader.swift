import ApplicationServices
import Foundation
import MSnipCore

/// 在目标进程的辅助功能树里读选区。坐标用 Quartz 屏幕点（主屏左上为原点）。
/// 跨进程查询可能等到超时，放在非主执行器上运行，鼠标监听与悬浮窗仍能响应下一次手势。
enum SelectionAXReader {
    /// 跨执行器只传递不可变身份，外部不能通过身份对象读写 AX 属性或修改超时。
    struct Identity: @unchecked Sendable, Equatable {
        private let element: AXUIElement
        init(_ element: AXUIElement) { self.element = element }
        static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.element, rhs.element) }
    }

    struct Probe: Sendable {
        // 手势前后必须比较同一种原文，不能把补出的换行当作一次新划词。
        var rawSelection: SelectionReading = .unavailable
        fileprivate var paragraphs: String?
        var selection: SelectionReading {
            if let paragraphs, case .text(_, let range, let bounds) = rawSelection {
                return .text(paragraphs, range: range, bounds: bounds)
            }
            return rawSelection
        }
        var window: Identity?
        var frame: CGRect?
        var element: Identity?
        var isEditable = false
        var trimTrailingLineSpaces = false

        func sameWindow(as other: Probe) -> Bool {
            if let window, let previous = other.window, window != previous { return false }
            return !SelectionGestureFilter.didWindowGeometryChange(before: other.frame, after: frame)
        }

        func differentElement(from other: Probe) -> Bool {
            guard let element, let previous = other.element else { return false }
            return element != previous
        }
    }

    enum MenuItemProbe {
        case enabled(AXUIElement), disabled, unavailable

        var item: AXUIElement? {
            if case .enabled(let item) = self { return item }
            return nil
        }

        var availability: SelectionGestureFilter.MenuCommandAvailability {
            switch self {
            case .enabled:     return .enabled
            case .disabled:    return .disabled
            case .unavailable: return .unavailable
            }
        }
    }

    private static let timeout: Float = 0.06

    private static func application(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return app
    }

    private static func focusedElement(in app: AXUIElement, pid: pid_t) -> AXUIElement? {
        if let focus = asElement(attribute(kAXFocusedUIElementAttribute, of: app)) { return focus }
        var owner: pid_t = 0
        guard let focus = asElement(attribute(kAXFocusedUIElementAttribute, of: AXUIElementCreateSystemWide())),
              AXUIElementGetPid(focus, &owner) == .success, owner == pid else { return nil }
        return focus
    }

    private static func element(in app: AXUIElement, at point: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success else { return nil }
        return hit
    }

    private static func attributes(_ keys: CFArray, of element: AXUIElement) -> [AnyObject]? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys, [], &values) == .success,
              let attributes = values as? [AnyObject], attributes.count == CFArrayGetCount(keys) else { return nil }
        return attributes
    }

    private static func isInput(_ role: String) -> Bool {
        role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole
    }

    static func read(pid: pid_t, at point: CGPoint? = nil, preflight: Bool = false,
                     trimTrailingLineSpaces: Bool = false) async -> Probe {
        let blocked = Probe(rawSelection: .blocked)
        guard pid > 0, AXIsProcessTrusted(), !Task.isCancelled else { return blocked }
        let app = application(pid)
        var probe = Probe()
        probe.trimTrailingLineSpaces = trimTrailingLineSpaces
        if point != nil, let window = focusedWindow(of: app) {
            probe.window = Identity(window)
            probe.frame = windowFrame(window)
        }
        guard !Task.isCancelled else { return blocked }
        // Chromium 收到应用级 AXRole 查询才按需建立网页 AX 树。只读角色即可，无需强开屏幕阅读器模式。
        _ = attribute(kAXRoleAttribute, of: app)
        let hit = point.flatMap { element(in: app, at: $0) }
        let focused = focusedElement(in: app, pid: pid)

        // 命中的字块、承载选区的文档、焦点输入框可能是不同节点。先检查两条父链的密码保护，再取任何文字。
        // GPU/Metal 终端（如 Ghostty）对 hit 节点的批量查询可能超时或不支持，此时应跳出当前链继续检查 focused，而非直接放弃。
        let ancestryAttributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXParentAttribute,
                                  "AXContainsProtectedContent", "AXEditable"] as CFArray
        var restore = !preflight
        var candidates: [(element: AXUIElement, role: String)] = []
        var hitChrome = false
        for (isHitLeaf, leaf) in [(true, hit), (false, focused)] {
            var current = leaf
            for _ in 0..<12 {
                guard !Task.isCancelled else { return blocked }
                guard let node = current, !candidates.contains(where: { CFEqual($0.element, node) }) else { break }
                AXUIElementSetMessagingTimeout(node, timeout)
                guard let attrs = attributes(ancestryAttributes, of: node) else { break }
                let role = attrs[0] as? String ?? ""
                if role == kAXSecureTextFieldSubrole || attrs[1] as? String == kAXSecureTextFieldSubrole
                    || (attrs[3] as? NSNumber)?.boolValue == true { return blocked }
                let chrome = (isHitLeaf && hit != nil && CFEqual(node, hit!) && SelectionGestureFilter.isIgnoredChromeRole(role))
                    || (point != nil && (role == kAXScrollBarRole || role == kAXSplitterRole || role == kAXSliderRole))
                if chrome {
                    // 按下命中滚动条/标签栏等控件立即拦截；正文起拖松手略微越界时仍检查焦点正文 AX 选区，但禁止剪贴板兜底。
                    if preflight || !isHitLeaf { return blocked }
                    candidates.removeAll()
                    hitChrome = true
                    break
                }
                if role == kAXWindowRole || role == kAXApplicationRole { break }
                // 富文本输入框下的静态文字也能返回网页 marker，保留编辑器原文。
                if isInput(role) || (attrs[4] as? NSNumber)?.boolValue == true { restore = false }
                candidates.append((node, role))
                if role == "AXWebArea" { break }
                current = asElement(attrs[2])
            }
        }
        for node in candidates {
            guard !Task.isCancelled else { return blocked }
            var markers: CFTypeRef?
            let reading = selectedText(
                of: node.element, role: node.role, needBounds: point != nil,
                trimTrailingLineSpaces: trimTrailingLineSpaces, markers: &markers
            )
            if case .text(let text, _, _) = reading {
                probe.rawSelection = reading
                probe.element = Identity(node.element)
                probe.isEditable = isEditableElement(node.element, role: node.role)
                if restore, let markers, !probe.isEditable {
                    probe.paragraphs = paragraphs(text, markers: markers, of: node.element)
                    if Task.isCancelled { return blocked }
                }
                return probe
            }
            // 网页、终端等常有空的子节点。只认正在操作的输入框确实报告了空选区。
            if case .empty = reading, let focused, CFEqual(node.element, focused),
               let hit, CFEqual(node.element, hit) { probe.rawSelection = .empty }
        }
        return hitChrome ? blocked : probe
    }

    private static func focusedWindow(of app: AXUIElement) -> AXUIElement? {
        guard let win = asElement(attribute(kAXFocusedWindowAttribute, of: app))
            ?? asElement(attribute(kAXMainWindowAttribute, of: app)) else { return nil }
        AXUIElementSetMessagingTimeout(win, timeout)
        return win
    }

    /// 点击相对路径后才读取源窗口公开的文档或工作目录，不从标题、终端输出或剪贴板推断。
    static func pathContext(pid: pid_t) -> (window: AXUIElement?, document: String?) {
        guard pid > 0, AXIsProcessTrusted() else { return (nil, nil) }
        guard let window = focusedWindow(of: application(pid)) else { return (nil, nil) }
        for key in [kAXDocumentAttribute, kAXURLAttribute] {
            let value = attribute(key, of: window)
            if let url = value as? URL, url.isFileURL { return (window, url.absoluteString) }
            if let s = value as? String, s.hasPrefix("/") || s.lowercased().hasPrefix("file://") { return (window, s) }
        }
        return (window, nil)
    }

    /// 读取目标进程前台窗口的几何矩形（用于校验拖选前后窗口未移动或缩放，排除标题栏拖拽与缩放分栏）
    private static func windowFrame(_ win: AXUIElement) -> CGRect? {
        let frameAttributes = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
        guard let attrs = attributes(frameAttributes, of: win),
              CFGetTypeID(attrs[0]) == AXValueGetTypeID(), CFGetTypeID(attrs[1]) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(attrs[0] as! AXValue, .cgPoint, &origin),
              AXValueGetValue(attrs[1] as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func isTerminal(pid: pid_t, bundleID: String?) async -> Bool {
        ClipboardTerminalAdapter.isTerminalBundleID(bundleID)
            || (ClipboardTerminalAdapter.isEditorBundleID(bundleID)
                && EditorTerminalFocusDetector.detectFocusedTarget(pid: pid) == .terminal)
    }

    /// 非激活浮层不会改变 frontmostApplication。复制前还要从系统检查实际命中和焦点的归属。
    static func recheckBeforeCopy(pid: pid_t, at point: CGPoint, probe: Probe) async -> SelectionReading {
        guard !Task.isCancelled, AXIsProcessTrusted() else { return .blocked }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit)
        let focus = asElement(attribute(kAXFocusedUIElementAttribute, of: system))
        guard hit != nil || focus != nil else { return .blocked }
        for case let element? in [hit, focus] {
            var owner: pid_t = 0
            guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return .blocked }
        }
        // 菜单枚举与等待修饰键松开期间可能切换了同一应用的窗口或焦点。
        let current = await read(pid: pid, at: point, trimTrailingLineSpaces: probe.trimTrailingLineSpaces)
        guard current.sameWindow(as: probe), probe.window == nil || current.window != nil else { return .blocked }
        return current.selection
    }

    /// 判断目标应用当前键盘焦点是否位于可编辑输入框（供翻译小窗区分「替换选中草稿」与普通「回填」）
    static func isFocusedElementEditable(pid: pid_t) -> Bool {
        guard pid > 0, AXIsProcessTrusted(), let el = focusedElement(in: application(pid), pid: pid) else { return false }
        AXUIElementSetMessagingTimeout(el, timeout)
        let role = attribute(kAXRoleAttribute, of: el) as? String ?? ""
        return isEditableElement(el, role: role)
    }

    private static func isEditableElement(_ element: AXUIElement, role: String) -> Bool {
        if !isInput(role), (attribute("AXEditable", of: element) as? NSNumber)?.boolValue == true { return true }
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
    }

    /// 鼠标位置下元素的 AX 角色（判断目标是不是本机的文字元素；远程桌面、虚拟机画面在本机只是像素，没有文字元素）
    static func elementRole(pid: pid_t, at point: CGPoint) -> String? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        guard let element = element(in: application(pid), at: point) else { return nil }
        AXUIElementSetMessagingTimeout(element, timeout)
        return attribute(kAXRoleAttribute, of: element) as? String
    }

    /// 键盘焦点所在元素的 AX 角色（快捷键取词与回填时按焦点判断，而不是鼠标位置）
    static func focusedElementRole(pid: pid_t) -> String? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        guard let focused = focusedElement(in: application(pid), pid: pid) else { return nil }
        AXUIElementSetMessagingTimeout(focused, timeout)
        return attribute(kAXRoleAttribute, of: focused) as? String
    }

    /// 只扫描顶栏前几个菜单的一级项，查找快捷键为 `⌘<key>`（不带其他修饰键）的标准菜单项，如「拷贝」`C`、「粘贴」`V`。
    /// 优先第 3 位「编辑」，跳过书签 / 历史这类大菜单；跨进程查询，放在非主执行器上调用
    static func probeMenuItem(pid: pid_t, commandKey: String) -> MenuItemProbe {
        guard pid > 0, AXIsProcessTrusted() else { return .unavailable }
        guard let menuBar = asElement(attribute(kAXMenuBarAttribute, of: application(pid))) else { return .unavailable }
        AXUIElementSetMessagingTimeout(menuBar, timeout)
        guard let topItems = attribute(kAXChildrenAttribute, of: menuBar) as? [AXUIElement], topItems.count > 1 else {
            return .unavailable
        }
        // macOS 标准菜单栏顺序为 Apple(0) / 应用(1) / 文件(2) / 编辑(3)，优先查编辑位以在 1 次遍历内命中
        let menuItemShortcutAttributes = [kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXEnabledAttribute] as CFArray
        let probeOrder = [3, 2, 4, 1].filter { $0 < topItems.count }
        for idx in probeOrder {
            if Task.isCancelled { return .unavailable }
            let barItem = topItems[idx]
            AXUIElementSetMessagingTimeout(barItem, timeout)
            guard let menus = attribute(kAXChildrenAttribute, of: barItem) as? [AXUIElement],
                  let menu = menus.first else { continue }
            AXUIElementSetMessagingTimeout(menu, timeout)
            guard let items = attribute(kAXChildrenAttribute, of: menu) as? [AXUIElement] else { continue }
            for item in items.prefix(40) {
                if Task.isCancelled { return .unavailable }
                AXUIElementSetMessagingTimeout(item, timeout)
                guard let attrs = attributes(menuItemShortcutAttributes, of: item) else { continue }
                guard let cmdChar = attrs[0] as? String, cmdChar.uppercased() == commandKey.uppercased() else { continue }
                // 0 (kAXMenuItemModifierNone) 表示只按 ⌘；排除 ⇧⌘ / ⌥⌘ / ⌃⌘ 组合（如「粘贴并匹配样式」）与不带 ⌘ 的项
                let mods = (attrs[1] as? NSNumber)?.uint32Value ?? 0
                guard mods == 0 else { continue }
                let enabled = (attrs[2] as? NSNumber)?.boolValue ?? true
                return enabled ? .enabled(item) : .disabled
            }
        }
        return .unavailable
    }

    /// 不发键盘事件，直接触发目标应用的菜单项（如「拷贝」「粘贴」）
    @discardableResult
    static func pressMenuItem(_ item: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(item, timeout)
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    private static func selectedText(of node: AXUIElement, role: String, needBounds: Bool,
                                     trimTrailingLineSpaces: Bool, markers: inout CFTypeRef?) -> SelectionReading {
        func clean(_ raw: String?) -> String? {
            guard let raw else { return nil }
            return nonblank(trimTrailingLineSpaces ? SelectionGestureFilter.trimmingTrailingLineSpaces(in: raw) : raw)
        }
        // 选中文字、范围和网页 marker 一次读取，减少跨进程往返。部分应用只支持单项查询。
        let selectionAttributes = ["AXSelectedTextMarkerRange", kAXSelectedTextAttribute, kAXSelectedTextRangeAttribute] as CFArray
        let batch = attributes(selectionAttributes, of: node)
        func read(_ index: Int, _ name: String) -> CFTypeRef? {
            guard let batch else { return attribute(name, of: node) }
            let value = batch[index]
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError { return nil }
            return value
        }
        // 网页跨节点的选区以文档 marker 为准。只交回原节点查询，不自行解码。
        if let selected = read(0, "AXSelectedTextMarkerRange"),
           let text = string(for: selected, attribute: "AXStringForTextMarkerRange", of: node) {
            markers = selected
            let rect = needBounds ? bounds(for: selected, attribute: "AXBoundsForTextMarkerRange", of: node) : nil
            return .text(text, bounds: rect)
        }
        let selected = read(1, kAXSelectedTextAttribute) as? String
        var text = clean(selected)
        var range = CFRange()
        guard let value = read(2, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0 else {
            if let text { return .text(text) }
            return .unavailable
        }
        if range.length <= 0 {
            if let text { return .text(text) }
            return selected == "" && (role == kAXTextAreaRole || role == kAXTextFieldRole) ? .empty : .unavailable
        }

        let span = NSRange(location: range.location, length: range.length)
        if text == nil { text = clean(parameterized(kAXStringForRangeParameterizedAttribute, value, of: node) as? String) }
        // 仅在有非空选区的原生文本框中才允许取全文并按 UTF-16 范围截取。
        if text == nil, SelectionGestureFilter.isTextElementRole(role),
           let full = attribute(kAXValueAttribute, of: node) as? String {
            text = clean(SelectionGestureFilter.selectedSubstring(in: full, range: span))
        }
        guard let text else { return .unavailable }
        let rect = needBounds ? bounds(for: value, attribute: kAXBoundsForRangeParameterizedAttribute, of: node) : nil
        return .text(text, range: span, bounds: rect)
    }

    private static func bounds(for range: CFTypeRef, attribute: String, of node: AXUIElement) -> CGRect? {
        var rect = CGRect.zero
        guard let value = parameterized(attribute, range, of: node), CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgRect, &rect), !rect.isEmpty, !rect.isInfinite else { return nil }
        return rect
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func asElement(_ raw: CFTypeRef?) -> AXUIElement? {
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private static func string(for range: CFTypeRef, attribute: String, of node: AXUIElement) -> String? {
        nonblank(parameterized(attribute, range, of: node) as? String)
    }

    private static func parameterized(_ name: String, _ parameter: CFTypeRef, of node: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(node, name as CFString, parameter, &value) == .success else { return nil }
        return value
    }

    private static func nonblank(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}

extension SelectionAXReader {
    // 旧 SDK 不一定声明了这些接口。只使用系统的 Copy 函数，不解码应用私有的 marker 字节。
    private struct Markers {
        typealias Copy = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
        let type: CFTypeID
        let start: Copy
        let end: Copy
        static let shared = Markers()

        private init?() {
            let handle = UnsafeMutableRawPointer(bitPattern: -2)
            guard let getType = dlsym(handle, "AXTextMarkerRangeGetTypeID"),
                  let first = dlsym(handle, "AXTextMarkerRangeCopyStartMarker"),
                  let last = dlsym(handle, "AXTextMarkerRangeCopyEndMarker") else { return nil }
            type = unsafeBitCast(getType, to: (@convention(c) () -> CFTypeID).self)()
            start = unsafeBitCast(first, to: Copy.self)
            end = unsafeBitCast(last, to: Copy.self)
        }
    }

    /// Chromium 可在同一段里混排链接、粗体和软折行。只按返回选区的节点确认的段落边界分行。
    private static func paragraphs(_ text: String, markers: CFTypeRef, of node: AXUIElement) -> String? {
        guard SelectionGestureFilter.canRestoreParagraphs(in: text), !Task.isCancelled else { return nil }
        // 跨进程查询不能在调用中取消。缩短单次等待，再限制整次恢复所用时间。
        AXUIElementSetMessagingTimeout(node, 0.01)
        defer { AXUIElementSetMessagingTimeout(node, timeout) }
        let deadline = DispatchTime.now().uptimeNanoseconds &+ 25_000_000
        func ready() -> Bool { !Task.isCancelled && DispatchTime.now().uptimeNanoseconds < deadline }
        let result = paragraphText(text, markers: markers) { key, parameter in
            guard ready() else { return nil }
            if let parameter { return parameterized(key, parameter, of: node) }
            return attribute(key, of: node)
        }
        return ready() ? result : nil
    }

    static func paragraphText(_ text: String, markers: CFTypeRef,
                              query: (String, CFTypeRef?) -> CFTypeRef?) -> String? {
        guard let api = Markers.shared, CFGetTypeID(markers) == api.type,
              let a = api.start(markers)?.takeRetainedValue(), let b = api.end(markers)?.takeRetainedValue()
        else { return nil }
        func ordered(_ left: CFTypeRef, _ right: CFTypeRef) -> CFTypeRef? {
            guard let range = query("AXTextMarkerRangeForUnorderedTextMarkers", [left, right] as CFArray),
                  CFGetTypeID(range) == api.type else { return nil }
            return range
        }
        // 反向拖选的锚点在后。跨节点的 AXIndexForTextMarker 不一定是文档内的连续偏移。
        guard let range = ordered(a, b), let first = api.start(range)?.takeRetainedValue(),
              let end = api.end(range)?.takeRetainedValue() else { return nil }
        var cursor = first
        func step() -> String? {
            // 段尾可能超过鼠标松开的位置。先取较早的端点，不读取末段中未选中的文字。
            guard let next = query("AXNextParagraphEndTextMarkerForTextMarker", cursor),
                  CFGetTypeID(next) == CFGetTypeID(first),
                  let tail = ordered(next, end), let stop = api.start(tail)?.takeRetainedValue() else { return nil }
            if CFEqual(cursor, stop) { return "" }
            if CFEqual(cursor, first), CFEqual(stop, end) { return nil }
            guard let segment = ordered(cursor, stop), let origin = api.start(segment)?.takeRetainedValue(),
                  CFEqual(origin, cursor), let part = query("AXStringForTextMarkerRange", segment) as? String else { return nil }
            if part.isEmpty { return "" }
            cursor = stop
            return part
        }
        let result = SelectionGestureFilter.restoringParagraphs(in: text) {
            guard let part = step() else { return nil }
            if !part.isEmpty { return part }
            // 全选时可能从容器边界起步。先确认文字起点与它之间没有字符，避免读到选区前面的内容。
            guard CFEqual(cursor, first),
                  let element = asElement(query("AXUIElementForTextMarker", first)),
                  let extent = query("AXTextMarkerRangeForUIElement", element), CFGetTypeID(extent) == api.type,
                  let start = api.start(extent)?.takeRetainedValue(), !CFEqual(start, first),
                  let gap = ordered(first, start),
                  (query("AXLengthForTextMarkerRange", gap) as? NSNumber)?.intValue == 0,
                  let adjusted = ordered(start, end),
                  let entire = query("AXStringForTextMarkerRange", adjusted) as? String,
                  entire.utf16.elementsEqual(text.utf16) else { return nil }
            cursor = start
            return step()
        }
        guard result != nil, let current = query("AXSelectedTextMarkerRange", nil),
              CFEqual(current, markers) else { return nil }
        return result
    }
}

import AppKit
import Carbon
import CoreGraphics
import Foundation
import MSnipCore

/// 双模全局快捷键管理器（同时原生支持单次快捷键、双击修饰键 `⌘⌘ / ⌥⌥` 与双击组合键 `⌘C ×2`）：
/// - 单次常规模式：零权限、零开销的 Carbon `RegisterEventHotKey`；
/// - 强制优先接管模式 / 双击组合键：`CGEventTap` 监听（双击组合键放行首击不干扰正常复制，仅在连按第二击时触发动作）；
/// - 双击单修饰键（未授辅助功能时自动回退）：通过零权限 `NSEvent` 全局/本地 `flagsChanged` 监听修饰键连按。
final class HotKeyManager {
    private static let signature: OSType = 0x4D53_4E50 // 'MSNP'

    var onTrigger: ((GlobalHotKeyAction) -> Void)?
    private(set) var isPriorityTapActive: Bool = false
    private(set) var failedActions: [GlobalHotKeyAction] = []
    /// 绑定了双击组合键（如 `⌘C ×2`）但尚未授予辅助功能权限时记录，供设置页精准提示
    private(set) var needsAccessibilityActions: [GlobalHotKeyAction] = []

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private let priorityTap = HotKeyEventTapEngine()
    private let fallbackDoubleMonitor = HotKeyFallbackDoubleTapMonitor()

    init() {
        installCarbonHandler()
        priorityTap.onTrigger = { [weak self] action in
            self?.onTrigger?(action)
        }
        priorityTap.onFreshCopyBeforeDoubleTap = { beforeCount in
            Task { @MainActor in SelectionTextGrabber.noteFreshUserCopy(beforeChangeCount: beforeCount) }
        }
        fallbackDoubleMonitor.onTrigger = { [weak self] action in
            self?.onTrigger?(action)
        }
    }

    deinit {
        unregisterAll()
        if let ref = eventHandlerRef {
            RemoveEventHandler(ref)
        }
    }

    /// 根据当前配置注册或卸载全部已启用的全局热键
    func apply(config: AppConfig) {
        unregisterAll()
        guard config.hotKeysEnabled else { return }

        var singleBindings: [(index: Int, action: GlobalHotKeyAction, combo: KeyCombo)] = []
        var prioritySingleMap: [KeyCombo: GlobalHotKeyAction] = [:]
        var doubleModifierMap: [KeyCombo: GlobalHotKeyAction] = [:]
        var doubleComboMap: [KeyCombo: GlobalHotKeyAction] = [:]

        for (index, action) in GlobalHotKeyAction.allCases.enumerated() {
            guard let combo = config.activeCombo(for: action) else { continue }
            if combo.isModifierOnly {
                doubleModifierMap[combo] = action
            } else if combo.isDoubleTap {
                doubleComboMap[combo] = action
            } else {
                singleBindings.append((index, action, combo))
                if config.forcePriorityHotKeys { prioritySingleMap[combo] = action }
            }
        }

        let wantsTap = !prioritySingleMap.isEmpty || !doubleModifierMap.isEmpty || !doubleComboMap.isEmpty
        var tapStarted = false
        if wantsTap {
            tapStarted = priorityTap.start(
                prioritySingles: prioritySingleMap,
                doubleModifiers: doubleModifierMap,
                doubleCombos: doubleComboMap
            )
            if tapStarted && config.forcePriorityHotKeys {
                isPriorityTapActive = true
            } else if config.forcePriorityHotKeys && !prioritySingleMap.isEmpty {
                MSnipLog.warning(.hotkey, "Priority event tap unavailable (accessibility not granted?); falling back to Carbon hotkeys")
            }
        } else if config.forcePriorityHotKeys {
            isPriorityTapActive = AXIsProcessTrusted()
        }

        if !tapStarted {
            if !doubleModifierMap.isEmpty || !doubleComboMap.isEmpty {
                fallbackDoubleMonitor.start(doubleModifiers: doubleModifierMap, localDoubleCombos: doubleComboMap)
            }
            if !doubleComboMap.isEmpty && !AXIsProcessTrusted() {
                needsAccessibilityActions = Array(doubleComboMap.values)
            }
        }

        // 未启用强制优先接管（或 Tap 因未授辅助功能回退）时，所有常规单次热键走 Carbon 注册
        if !isPriorityTapActive {
            for entry in singleBindings {
                let hotKeyID = UInt32(entry.index + 1)
                let eventID = EventHotKeyID(signature: Self.signature, id: hotKeyID)
                var ref: EventHotKeyRef?
                let status = RegisterEventHotKey(
                    entry.combo.keyCode,
                    entry.combo.carbonModifiers,
                    eventID,
                    GetApplicationEventTarget(),
                    0,
                    &ref
                )
                if status == noErr, let ref {
                    hotKeyRefs[hotKeyID] = ref
                } else {
                    if !failedActions.contains(entry.action) { failedActions.append(entry.action) }
                    MSnipLog.warning(.hotkey, "RegisterEventHotKey failed action=\(entry.action.rawValue) combo=\(entry.combo.displayString) status=\(status)")
                }
            }
        }
    }

    func unregisterAll() {
        priorityTap.stop()
        fallbackDoubleMonitor.stop()
        isPriorityTapActive = false
        failedActions.removeAll()
        needsAccessibilityActions.removeAll()
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
    }

    private func installCarbonHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr, hotKeyID.signature == HotKeyManager.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let idx = Int(hotKeyID.id) - 1
                let actions = GlobalHotKeyAction.allCases
                guard actions.indices.contains(idx) else {
                    return OSStatus(eventNotHandledErr)
                }
                let action = actions[idx]
                let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async { manager.onTrigger?(action) }
                return noErr
            },
            1,
            &eventType,
            userData,
            &eventHandlerRef
        )
    }
}

// MARK: - CGEventTap 全局键盘拦截引擎

/// 基于 macOS 公开 `CGEventTap`（`.cgSessionEventTap` + `.headInsertEventTap`）的头部优先热键拦截器：
/// - 优先级高于常规 Carbon 全局热键（其他截图/聊天/翻译软件）与系统符号热键；
/// - 仅对 MSnip 已绑定的少数键码做 O(1) 内存查表并消费事件，绝不记录或存储任何其他按键；
/// - `stop()` 会彻底停用、作废 `CFMachPort` 并从主 RunLoop 移除，关闭即零钩子、零副作用。
private final class HotKeyEventTapEngine {
    var onTrigger: ((GlobalHotKeyAction) -> Void)?
    var onFreshCopyBeforeDoubleTap: ((Int) -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var prioritySingles: [KeyCombo: GlobalHotKeyAction] = [:]
    private var doubleModifiers: [KeyCombo: GlobalHotKeyAction] = [:]
    private var doubleCombos: [KeyCombo: GlobalHotKeyAction] = [:]
    private var detector = HotKeyDoubleTapDetector()
    private(set) var isActive: Bool = false

    deinit {
        stop()
    }

    /// 尝试启动事件拦截/双击监听；若未授予「辅助功能」权限则返回 `false`（不留任何残留句柄）
    @discardableResult
    func start(
        prioritySingles: [KeyCombo: GlobalHotKeyAction],
        doubleModifiers: [KeyCombo: GlobalHotKeyAction],
        doubleCombos: [KeyCombo: GlobalHotKeyAction]
    ) -> Bool {
        stop()
        // 先静默确认辅助功能：未授权时创建事件拦截会弹出系统授权框（与权限引导同时出现），直接回退 Carbon / flagsChanged；
        // 授权后 AppController 收到 com.apple.accessibility.api 通知会重新 apply，自动切回 Tap 模式
        guard AXIsProcessTrusted() else { return false }

        // 安全红线：永不接管系统强制退出 (⌥⌘Esc)
        let forceQuitCombo = KeyCombo(keyCode: UInt32(kVK_Escape), carbonModifiers: UInt32(optionKey | cmdKey))
        var cleanSingles = prioritySingles
        cleanSingles.removeValue(forKey: forceQuitCombo)
        guard !cleanSingles.isEmpty || !doubleModifiers.isEmpty || !doubleCombos.isEmpty else { return false }

        self.prioritySingles = cleanSingles
        self.doubleModifiers = doubleModifiers
        self.doubleCombos = doubleCombos
        self.detector = HotKeyDoubleTapDetector()

        let hasDouble = !doubleModifiers.isEmpty || !doubleCombos.isEmpty
        var mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
        if hasDouble {
            mask |= (1 << CGEventType.flagsChanged.rawValue)
            mask |= (1 << CGEventType.leftMouseDown.rawValue)
            mask |= (1 << CGEventType.rightMouseDown.rawValue)
            mask |= (1 << CGEventType.otherMouseDown.rawValue)
        }
        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.tapCallback,
            userInfo: userInfo
        ) else {
            clearMaps()
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            clearMaps()
            return false
        }

        self.eventTap = tap
        self.runLoopSource = source
        self.isActive = true
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func clearMaps() {
        prioritySingles.removeAll()
        doubleModifiers.removeAll()
        doubleCombos.removeAll()
        detector.cancelPending()
    }

    /// 一键完全停用并彻底清理 MachPort 与 RunLoopSource（零残留、零副作用）
    func stop() {
        isActive = false
        clearMaps()
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
    }

    private static func carbonModifiers(from flags: CGEventFlags) -> UInt32 {
        var carbonMods: UInt32 = 0
        if flags.contains(.maskControl)   { carbonMods |= UInt32(controlKey) }
        if flags.contains(.maskAlternate) { carbonMods |= UInt32(optionKey) }
        if flags.contains(.maskShift)     { carbonMods |= UInt32(shiftKey) }
        if flags.contains(.maskCommand)   { carbonMods |= UInt32(cmdKey) }
        return carbonMods
    }

    private static let tapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let engine = Unmanaged<HotKeyEventTapEngine>.fromOpaque(userInfo).takeUnretainedValue()

        // 长时间待机或偶发超时导致系统自动暂停 Tap 时立即自愈重启用
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if engine.isActive, let tap = engine.eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard engine.isActive else { return Unmanaged.passUnretained(event) }

        if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown {
            engine.detector.cancelPending()
            return Unmanaged.passUnretained(event)
        }

        // 跳过本应用合成的取词/粘贴按键，防止合成 ⌘C 与用户真实按键拼接触发双击
        if event.getIntegerValueField(.eventSourceUserData) == EditorPasteMonitor.syntheticPasteTag {
            return Unmanaged.passUnretained(event)
        }

        let now = ProcessInfo.processInfo.systemUptime
        let rawCode = event.getIntegerValueField(.keyboardEventKeycode)
        let carbonMods = carbonModifiers(from: event.flags)

        if type == .flagsChanged {
            if !engine.doubleModifiers.isEmpty,
               case .doubleTapped(let dbl) = engine.detector.feedFlagsChanged(
                   keyCode: UInt16(clamping: rawCode), activeCarbonModifiers: carbonMods, now: now
               ),
               let action = engine.doubleModifiers[dbl] {
                DispatchQueue.main.async { [weak engine] in engine?.onTrigger?(action) }
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt32(clamping: rawCode)
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let singleCombo = KeyCombo(keyCode: keyCode, carbonModifiers: carbonMods)

        if let action = engine.prioritySingles[singleCombo] {
            engine.detector.cancelPending()
            // 长按连发也一并消费防止泄漏给底层冲突应用，但仅在首次按下时触发 MSnip 动作
            if !isRepeat {
                DispatchQueue.main.async { [weak engine] in engine?.onTrigger?(action) }
            }
            return nil
        }

        if !engine.doubleCombos.isEmpty || !engine.doubleModifiers.isEmpty {
            let validCombo = KeyCombo.from(keyCode: keyCode, carbonModifiers: carbonMods)
            let isCmdC = !isRepeat && keyCode == UInt32(kVK_ANSI_C) && carbonMods == UInt32(cmdKey)
            let pbCount = isCmdC ? NSPasteboard.general.changeCount : 0
            let step = engine.detector.feedKeyDown(combo: validCombo, isRepeat: isRepeat, now: now, pasteboardCount: pbCount)
            if let dbl = step.doubleTap, let action = engine.doubleCombos[dbl] {
                if isCmdC, let before = step.firstTapPasteboardCount {
                    engine.onFreshCopyBeforeDoubleTap?(before)
                }
                DispatchQueue.main.async { [weak engine] in engine?.onTrigger?(action) }
                return nil
            }
        }
        return Unmanaged.passUnretained(event)
    }
}

/// 未授予辅助功能权限时的零权限双击修饰键监听兜底（`flagsChanged` 在 macOS 上无需辅助功能即可跨应用接收）
private final class HotKeyFallbackDoubleTapMonitor {
    var onTrigger: ((GlobalHotKeyAction) -> Void)?

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var doubleModifiers: [KeyCombo: GlobalHotKeyAction] = [:]
    private var localDoubleCombos: [KeyCombo: GlobalHotKeyAction] = [:]
    private var detector = HotKeyDoubleTapDetector()

    deinit {
        stop()
    }

    func start(
        doubleModifiers: [KeyCombo: GlobalHotKeyAction],
        localDoubleCombos: [KeyCombo: GlobalHotKeyAction]
    ) {
        stop()
        guard !doubleModifiers.isEmpty || !localDoubleCombos.isEmpty else { return }
        self.doubleModifiers = doubleModifiers
        self.localDoubleCombos = localDoubleCombos
        self.detector = HotKeyDoubleTapDetector()

        if !doubleModifiers.isEmpty {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] ev in
                self?.handleEvent(ev, allowComboTrigger: false)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] ev in
            guard let self else { return ev }
            let consumed = self.handleEvent(ev, allowComboTrigger: true)
            return consumed ? nil : ev
        }
    }

    func stop() {
        if let m = globalMonitor { NSEvent.removeMonitor(m); globalMonitor = nil }
        if let m = localMonitor { NSEvent.removeMonitor(m); localMonitor = nil }
        doubleModifiers.removeAll()
        localDoubleCombos.removeAll()
        detector.cancelPending()
    }

    @discardableResult
    private func handleEvent(_ event: NSEvent, allowComboTrigger: Bool) -> Bool {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            detector.cancelPending()
            return false
        case .flagsChanged:
            let mods = KeyCombo.carbonModifiers(from: event.modifierFlags)
            if case .doubleTapped(let dbl) = detector.feedFlagsChanged(
                keyCode: event.keyCode, activeCarbonModifiers: mods, now: ProcessInfo.processInfo.systemUptime
            ), let action = doubleModifiers[dbl] {
                DispatchQueue.main.async { [weak self] in self?.onTrigger?(action) }
            }
            return false
        case .keyDown:
            let combo = KeyCombo.from(event: event)
            let step = detector.feedKeyDown(
                combo: combo, isRepeat: event.isARepeat, now: ProcessInfo.processInfo.systemUptime
            )
            if allowComboTrigger, let dbl = step.doubleTap, let action = localDoubleCombos[dbl] {
                DispatchQueue.main.async { [weak self] in self?.onTrigger?(action) }
                return true
            }
            return false
        default:
            return false
        }
    }
}

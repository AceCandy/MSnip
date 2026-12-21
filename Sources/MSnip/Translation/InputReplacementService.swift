import AppKit
import ApplicationServices
import Foundation
import MSnipCore

/// 焦点输入框「翻译并原地替换」协调器（零弹窗、不抢外部焦点、兼容原生输入框与浏览器/Electron 富文本）：
/// - 有选中文字时仅替换选中部分；光标停留在输入框内未选中文字时，自动全选当前输入框整段替换；
/// - 读取优先级：标准 AX 选区范围 → Chromium/WebKit `AXTextMarkerRange` 富文本标记 → 受控无损剪贴板兜底；
/// - 写回前严格核验前台应用、焦点控件、原文与选区未变化，防止异步等待期间切窗或继续打字造成错位覆盖；
/// - 写回走带瞬态标记的 `⌘V` 并在目标应用读取后无损还原原剪贴板，完整保留外部应用的 `⌘Z` 撤销栈。
@MainActor
enum InputReplacementService {
    /// 读不到选区坐标时，用实际输入活动拒绝已经过期的写回。合成按键投到指定进程。
    private struct InputActivity: Equatable {
        let keys = CGEventSource.counterForEventType(.hidSystemState, eventType: .keyDown)
        let left = CGEventSource.counterForEventType(.hidSystemState, eventType: .leftMouseDown)
        let right = CGEventSource.counterForEventType(.hidSystemState, eventType: .rightMouseDown)
    }

    private struct InputFocus: Sendable {
        let pid: pid_t
        let element: SelectionAXReader.Identity
    }

    private enum AXReadOutcome: Sendable {
        case resolved(SelectionAXReader.Identity, InputReplacementSnapshot)
        case editableNeedsClipboard(SelectionAXReader.Identity)
        case failure(InputReplacementFailure)
    }

    private static var activeTask: Task<Void, Never>?
    private static var activeToken: UInt64 = 0
    private nonisolated static let axTimeout: Float = 0.12

    static func cancelActive() {
        activeToken &+= 1
        activeTask?.cancel()
        activeTask = nil
        ToastHUD.dismissImmediate()
    }

    static func trigger(
        preferredFrontApp: NSRunningApplication? = nil,
        onRecordHistory: ((TextTranslationHistoryItem) -> Void)? = nil,
        onRequestAccessibility: @escaping @MainActor () -> Void
    ) {
        activeTask?.cancel()
        activeToken &+= 1
        let token = activeToken

        guard AXIsProcessTrusted() else {
            ToastHUD.show(
                message: InputReplacementFailure.missingAccessibility.userMessage,
                actionTitle: L("前往开启 ›"),
                essential: true,
                onAction: onRequestAccessibility
            )
            return
        }

        let frontApp = SelectionTextGrabber.currentExternalFrontmostApp() ?? preferredFrontApp
        guard let frontApp, !frontApp.isTerminated,
              frontApp.bundleIdentifier != Bundle.main.bundleIdentifier else {
            ToastHUD.show(message: InputReplacementFailure.readOnlyField.userMessage, essential: true)
            return
        }

        if TextTranslationPipeline.isSensitiveBundleID(frontApp.bundleIdentifier) {
            MSnipLog.info(.translation, "Translate & Replace skipped for sensitive app")
            ToastHUD.show(message: InputReplacementFailure.sensitiveApp.userMessage, essential: true)
            return
        }

        let pid = frontApp.processIdentifier
        let appKey = TranslationService.appMemoryKey(for: frontApp)
        activeTask = Task { @MainActor in
            defer { if activeToken == token { activeTask = nil } }
            await run(pid: pid, appKey: appKey, token: token, onRecordHistory: onRecordHistory)
        }
    }

    private static func run(
        pid: pid_t,
        appKey: String?,
        token: UInt64,
        onRecordHistory: ((TextTranslationHistoryItem) -> Void)?
    ) async {
        // 1) 在后台线程读取目标进程 AX 焦点输入框与文本快照，避免跨进程 IPC 阻塞主线程
        let activity = InputActivity()
        let initialRead: AXReadOutcome = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: readEditableInput(pid: pid)) }
        }
        guard !Task.isCancelled, activeToken == token else { return }

        let focus: InputFocus
        let snapshot: InputReplacementSnapshot
        switch initialRead {
        case .resolved(let element, let value):
            focus = InputFocus(pid: pid, element: element)
            snapshot = value
        case .editableNeedsClipboard(let element):
            focus = InputFocus(pid: pid, element: element)
            let input = commands(for: focus, activity: activity, expected: nil)
            let copied = await SelectionTextGrabber.copyFromFocusedInput(input, allowSelectAll: true)
            guard !Task.isCancelled, activeToken == token else { return }
            switch copied {
            case .success(let value): snapshot = value
            case .failure(let err): showFailure(err); return
            }
        case .failure(let err):
            showFailure(err); return
        }
        guard isCurrent(focus, activity: activity) else { showFailure(.focusChanged); return }

        // 2) 非激活轻提示（不抢外部焦点）+ 复用统一翻译引擎（自动跟随默认引擎与默认目标语言）
        let pending = ToastHUD.showPending(message: L("正在翻译并替换…"), actionTitle: L("取消")) {
            cancelActive()
        }
        defer { pending.dismiss() }
        let resolved = TranslationService.shared.resolveReplaceTarget(
            appKey: appKey,
            draftText: snapshot.sourceText
        )
        let targetLang = resolved.target
        let res: TranslationService.RunResult
        do {
            res = try await TranslationService.shared.translateDocument(
                text: snapshot.sourceText,
                sourceOverride: .auto,
                targetOverride: targetLang,
                mode: .translate,
                hostWindow: nil
            )
        } catch {
            guard !Task.isCancelled, activeToken == token else { return }
            pending.dismiss()
            showFailure(.translationFailed(error.localizedDescription))
            return
        }
        guard !Task.isCancelled, activeToken == token else { return }

        let trimmedResult = res.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedResult.isEmpty else {
            pending.dismiss()
            showFailure(.translationFailed(L("译文为空")))
            return
        }

        // 保留选区首尾水平空白，避免句中选中带空格词条替换后与邻词黏连
        let leadingWS = snapshot.sourceText.prefix(while: { $0 == " " || $0 == "\t" })
        let trailingWS = String(snapshot.sourceText.reversed().prefix(while: { $0 == " " || $0 == "\t" }).reversed())
        let finalText = "\(leadingWS)\(trimmedResult)\(trailingWS)"

        let input = commands(for: focus, activity: activity, expected: snapshot)
        // 剪贴板取全段时已经选中过整段。只允许复读现有选区，绝不再次全选后来输入的内容。
        if snapshot.captureKind == .clipboardFallback {
            let reread = await SelectionTextGrabber.copyFromFocusedInput(input, allowSelectAll: false)
            guard !Task.isCancelled, activeToken == token else { return }
            let failure: InputReplacementFailure?
            switch reread {
            case .success(let after): failure = InputReplacementSnapshot.validateUnchanged(before: snapshot, after: after)
            case .failure(let err): failure = err
            }
            if let failure { pending.dismiss(); offerCopy(finalText, reason: failure); return }
        }

        let failure = await SelectionTextGrabber.pasteTextLosslessly(
            finalText, selectAllFirst: snapshot.replacesWholeInput && snapshot.captureKind != .clipboardFallback,
            into: input
        )
        guard !Task.isCancelled, activeToken == token else { return }
        if let failure {
            pending.dismiss()
            offerCopy(finalText, reason: failure)
        } else {
            onRecordHistory?(TextTranslationHistoryItem(
                sourceText: snapshot.sourceText.trimmingCharacters(in: .whitespacesAndNewlines),
                translatedText: trimmedResult,
                sourceLang: .auto,
                targetLang: targetLang,
                mode: .translate,
                providerName: res.providerName,
                profileID: res.profileID
            ))
            let doneMsg = resolved.reversedFromMemory
                ? L("✓ 已反译为%@", targetLang.shortDisplayName)
                : L("✓ 已原地替换")
            ToastHUD.show(
                message: doneMsg,
                subtitle: res.skippedDefault?.localizedMessage(using: res.providerName),
                essential: res.skippedDefault != nil
            )
            MSnipLog.info(.translation, "Translate & Replace succeeded kind=\(snapshot.captureKind.rawValue) whole=\(snapshot.replacesWholeInput)")
        }
    }

    private static func isCurrent(_ focus: InputFocus, activity: InputActivity) -> Bool {
        !Task.isCancelled && InputActivity() == activity &&
            NSWorkspace.shared.frontmostApplication?.processIdentifier == focus.pid
    }

    private static func commands(for focus: InputFocus, activity: InputActivity,
                                 expected: InputReplacementSnapshot?) -> SelectionTextGrabber.ReplacementInput {
        SelectionTextGrabber.ReplacementInput(
            isCurrent: { isCurrent(focus, activity: activity) },
            verify: { all in await verifyFocus(focus, expected: expected, afterSelectAll: all) },
            send: { key in
                isCurrent(focus, activity: activity) && AXIsProcessTrusted()
                    && SelectionTextGrabber.postSyntheticCommandKey(key, to: focus.pid)
            },
            bundleID: NSRunningApplication(processIdentifier: focus.pid)?.bundleIdentifier
        )
    }

    private nonisolated static func verifyFocus(_ focus: InputFocus, expected: InputReplacementSnapshot?,
                                                afterSelectAll: Bool) async -> InputReplacementFailure? {
        let resolved = resolveFocusedEditableElement(pid: focus.pid)
        if let failure = resolved.failure { return failure }
        guard let current = resolved.element, SelectionAXReader.Identity(current) == focus.element else { return .controlChanged }
        // 剪贴板模式在发送前另做二次复制比对。原先能通过 AX 读取的控件必须仍然可读。
        guard let expected, expected.captureKind != .clipboardFallback else { return nil }
        switch readSnapshot(from: current) {
        case .success(let after):
            return InputReplacementSnapshot.validateUnchanged(before: expected, after: after, afterSelectAll: afterSelectAll)
        case .failure(.emptyContent), .failure(.textTooLong): return .contentChanged
        case .failure(let error): return error
        }
    }

    private static func offerCopy(_ text: String, reason: InputReplacementFailure) {
        ToastHUD.show(message: reason.userMessage, actionTitle: L("复制译文"), essential: true) {
            ClipboardAndSave.copyText(text)
        }
    }

    private static func showFailure(_ failure: InputReplacementFailure) {
        MSnipLog.info(.translation, "Translate & Replace stopped: \(failure.logTag)")
        ToastHUD.show(message: failure.userMessage, essential: true)
    }

    // MARK: - Cross-Process AX Read (Native Range + Chromium/WebKit TextMarkers)

    private nonisolated static func readEditableInput(pid: pid_t) -> AXReadOutcome {
        let resolved = resolveFocusedEditableElement(pid: pid)
        if let err = resolved.failure { return .failure(err) }
        guard let editable = resolved.element else { return .failure(.readOnlyField) }

        switch readSnapshot(from: editable) {
        case .success(let snap):
            return .resolved(.init(editable), snap)
        case .failure(.unreadable):
            return .editableNeedsClipboard(.init(editable))
        case .failure(let err):
            return .failure(err)
        }
    }

    private nonisolated static func resolveFocusedEditableElement(pid: pid_t) -> (element: AXUIElement?, failure: InputReplacementFailure?) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, axTimeout)
        // 触发 Chromium/Electron 按需激活网页 AX 树（只读角色，不开启屏幕阅读器模式）
        _ = axAttribute(kAXRoleAttribute, of: app)

        var focused = asAXElement(axAttribute(kAXFocusedUIElementAttribute, of: app))
        if focused == nil, let sysFocus = asAXElement(axAttribute(kAXFocusedUIElementAttribute, of: AXUIElementCreateSystemWide())) {
            var owner: pid_t = 0
            if AXUIElementGetPid(sysFocus, &owner) == .success, owner == pid {
                focused = sysFocus
            }
        }
        guard let leaf = focused else { return (nil, .readOnlyField) }

        // 向上最多回溯 6 层：先确保父链无密码保护，同时定位最近的可编辑容器（适配网页 contenteditable 子节点）
        var current: AXUIElement? = leaf
        var candidate: AXUIElement?
        for _ in 0..<6 {
            guard let node = current else { break }
            AXUIElementSetMessagingTimeout(node, axTimeout)
            let role = axAttribute(kAXRoleAttribute, of: node) as? String ?? ""
            let subrole = axAttribute(kAXSubroleAttribute, of: node) as? String
            let protected = (axAttribute("AXContainsProtectedContent", of: node) as? NSNumber)?.boolValue == true
            if protected || InputReplacementSnapshot.isProtectedRole(role: role, subrole: subrole) {
                return (nil, .sensitiveApp)
            }
            if candidate == nil {
                var settable: DarwinBoolean = false
                _ = AXUIElementIsAttributeSettable(node, kAXValueAttribute as CFString, &settable)
                let editableFlag = (axAttribute("AXEditable", of: node) as? NSNumber)?.boolValue
                if InputReplacementSnapshot.isEditableRole(
                    role: role, subrole: subrole, isValueSettable: settable.boolValue, isAXEditable: editableFlag
                ) {
                    candidate = node
                }
            }
            if role == kAXWindowRole || role == kAXApplicationRole { break }
            current = asAXElement(axAttribute(kAXParentAttribute, of: node))
        }
        return (candidate, candidate == nil ? .readOnlyField : nil)
    }

    private nonisolated static func readSnapshot(from element: AXUIElement) -> Result<InputReplacementSnapshot, InputReplacementFailure> {
        AXUIElementSetMessagingTimeout(element, axTimeout)
        let placeholder = axAttribute(kAXPlaceholderValueAttribute, of: element) as? String

        // 通道 1：标准 AX UTF-16 选区范围（原生 AppKit / SwiftUI / 多数标准输入框）
        if let rangeRes = readRangeSnapshot(from: element, placeholder: placeholder) {
            return rangeRes
        }
        // 通道 2：Chromium / WebKit 富文本标记（Chrome / Arc / Safari / Electron contenteditable）
        if let markerRes = readTextMarkerSnapshot(from: element, placeholder: placeholder) {
            return markerRes
        }
        return .failure(.unreadable)
    }

    private nonisolated static func readRangeSnapshot(
        from element: AXUIElement,
        placeholder: String?
    ) -> Result<InputReplacementSnapshot, InputReplacementFailure>? {
        let count = (axAttribute(kAXNumberOfCharactersAttribute, of: element) as? NSNumber)?.intValue
        if count == 0 { return .failure(.emptyContent) }

        guard let selVal = axAttribute(kAXSelectedTextRangeAttribute, of: element),
              CFGetTypeID(selVal) == AXValueGetTypeID() else {
            return nil
        }
        var cfRange = CFRange()
        guard AXValueGetValue(selVal as! AXValue, .cfRange, &cfRange),
              cfRange.location >= 0, cfRange.length >= 0 else {
            return nil
        }
        let nsRange = NSRange(location: cfRange.location, length: cfRange.length)

        var fullText = axAttribute(kAXValueAttribute, of: element) as? String
        if fullText == nil, let count, count > 0 {
            var fullCF = CFRange(location: 0, length: count)
            if let param = AXValueCreate(.cfRange, &fullCF) {
                fullText = axParameterized(kAXStringForRangeParameterizedAttribute, param: param, of: element) as? String
            }
        }
        guard let fullText else { return nil }

        let selectedOverride: String? = (nsRange.length > 0)
            ? ((axParameterized(kAXStringForRangeParameterizedAttribute, param: selVal, of: element) as? String)
                ?? (axAttribute(kAXSelectedTextAttribute, of: element) as? String))
            : nil

        return InputReplacementSnapshot.makeFromRange(
            fullText: fullText,
            range: nsRange,
            characterCount: count,
            placeholder: placeholder,
            selectedOverride: selectedOverride
        )
    }

    private nonisolated static func readTextMarkerSnapshot(
        from element: AXUIElement,
        placeholder: String?
    ) -> Result<InputReplacementSnapshot, InputReplacementFailure>? {
        guard let fieldRange = axParameterized("AXTextMarkerRangeForUIElement", param: element, of: element),
              let documentText = axParameterized("AXStringForTextMarkerRange", param: fieldRange, of: element) as? String else {
            return nil
        }
        // 读取失败不能证明没有选区。首次读取走受控复制，写回前复读失败则停止。
        guard let selRange = axAttribute("AXSelectedTextMarkerRange", of: element),
              let selectedText = axParameterized("AXStringForTextMarkerRange", param: selRange, of: element) as? String
        else { return nil }
        return InputReplacementSnapshot.makeFromMarkers(
            documentText: documentText,
            selectedText: selectedText,
            placeholder: placeholder
        )
    }

    private nonisolated static func axAttribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private nonisolated static func axParameterized(_ name: String, param: CFTypeRef, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, name as CFString, param, &value) == .success else { return nil }
        return value
    }

    private nonisolated static func asAXElement(_ raw: CFTypeRef?) -> AXUIElement? {
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }
}

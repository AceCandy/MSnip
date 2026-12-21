#if DEBUG
import AppKit
import MSnipCore

/// 通过实际窗口和表单事件核对持久化次数，所有凭据和文件操作都由内存替身承接。
@MainActor
enum DebugSettingsPersistenceAudit {
    static func run() -> [String] {
        var profile = TranslationProviderProfile.makePreset(.openAICompatible)
        profile.isEnabled = false
        profile.apiKey = " fixture-key "
        var translation = TranslationSettingsConfig(profiles: [profile])
        var ocr = OCRRecognitionConfig(), latex = LatexRecognitionConfig()
        ocr.baiduSecretKey = " fixture-ocr "
        latex.simpleTexToken = " fixture-latex "
        var writes: [String] = [], notifications = 0
        var failOCR = false, failTranslation = false, readModes: [Bool] = []
        let settings = TranslationSettingsWindow()
        settings.persistence = SettingsPersistence(
            loadTranslation: { translation },
            loadOCR: { readModes.append(translation.preferKeychainStorage); return ocr },
            loadLatex: { readModes.append(translation.preferKeychainStorage); return latex },
            saveTranslation: {
                writes.append("translation")
                guard !failTranslation else { return false }
                translation = $0
                return true
            },
            saveOCR: { config, keychain, _ in
                writes.append(keychain ? "ocr.keychain" : "ocr.file")
                guard !failOCR else { return false }
                ocr = config
                return true
            },
            saveLatex: { config, keychain, _ in latex = config; writes.append(keychain ? "latex.keychain" : "latex.file"); return true },
            notify: { notifications += 1 }, saveWindowSize: { _ in })
        var appConfig = AppConfig()
        appConfig.hotKeysEnabled = false  // 扫描页不向 Carbon 注册任何热键
        settings.appConfigProvider = { appConfig }
        settings.onAppConfigMutated = { $0(&appConfig); writes.append("app") }
        let event = Notification(name: NSWindow.didResignKeyNotification)
        var failures: [String] = []
        func expect(_ ok: Bool, _ message: String) { if !ok { failures.append(message) } }
        func expectEvents(_ expected: [String], _ count: Int, _ message: String) {
            expect(writes == expected && notifications == count, "\(message) (writes=\(writes), notifications=\(notifications))")
            writes.removeAll(); notifications = 0
        }

        settings.prepareToShow(tab: .general)
        if let toggle = settings.modeControls.extra.autoAddScreenshotsToShelfSwitch {
            let legacy = try? JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
            expect(toggle.isOn && legacy?.autoAddScreenshotsToShelf == true, "Existing configurations should include screenshots")
            for on in [false, true] {
                toggle.onToggle?(on)
                settings.refreshGeneralPageUI()
                let data = try? JSONEncoder().encode(appConfig)
                let roundTrip = data.flatMap { try? JSONDecoder().decode(AppConfig.self, from: $0) }
                expect(toggle.isOn == on && roundTrip?.autoAddScreenshotsToShelf == on, "Shelf setting must round-trip")
                expectEvents(["app"], 0, "Save each shelf change once")
            }
        } else { failures.append("Missing screenshot automation switch") }
        // 只有一个持久化选项。旧开关与未知值都能回退，不把刷新 UI 当成用户操作。
        func decodedMode(_ json: String) -> AutoSnapMode? {
            (try? JSONDecoder().decode(AppConfig.self, from: Data(json.utf8)))?.autoSnapMode
        }
        expect(decodedMode("{}") == .windowAndControls, "Auto-detect default")
        expect(decodedMode(#"{"autoSnapEnabled":true}"#) == .windowAndControls, "Legacy auto-detect on")
        expect(decodedMode(#"{"autoSnapEnabled":false}"#) == .off, "Legacy auto-detect off")
        expect(decodedMode(#"{"autoSnapMode":99,"autoSnapEnabled":false}"#) == .off, "Unknown auto-detect mode")
        expect(decodedMode(#"{"autoSnapMode":1,"autoSnapEnabled":false}"#) == .windowOnly, "New mode takes precedence")
        for mode in [AutoSnapMode.windowOnly, .off, .windowAndControls] {
            let control = settings.autoSnapSegment!
            let segment = control.segmentRects()[mode.rawValue]
            let point = control.convert(CGPoint(x: segment.midX, y: segment.midY), to: nil)
            guard let click = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                               windowNumber: control.window?.windowNumber ?? 0, context: nil,
                                               eventNumber: 0, clickCount: 1, pressure: 1) else {
                failures.append("Could not create auto-detect click")
                continue
            }
            control.mouseDown(with: click)
            control.mouseDown(with: click)
            expect(appConfig.autoSnapMode == mode, "Auto-detect selection must update the app config")
            if let data = try? JSONEncoder().encode(appConfig),
               let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                expect((saved["autoSnapEnabled"] as? Bool) == (mode != .off), "Keep legacy auto-detect key for downgrades")
                expect(decodedMode(String(decoding: data, as: UTF8.self)) == mode, "Auto-detect mode must round-trip")
            } else { failures.append("Could not encode auto-detect settings") }
            control.selectedIndex = (mode.rawValue + 1) % 3
            settings.refreshGeneralPageUI()
            expect(control.selectedIndex == mode.rawValue, "Reload saved auto-detect mode")
            expectEvents(["app"], 0, "Save each auto-detect change exactly once")
        }
        for tab in TranslationSettingsWindow.SettingsTab.allCases {
            settings.switchTab(tab)
            settings.windowDidResignKey(event)
        }
        settings.windowWillClose(event)
        expectEvents([], 0, "Browsing, losing focus and closing must not save")
        expect(translation.profiles == [profile], "Browsing must preserve disabled services and their original fields")

        let second = TranslationProviderProfile.makePreset(.googleFree)
        translation.profiles.append(second)
        settings.prepareToShow(tab: .translation)
        // 翻译窗在设置打开期间独立更新偏好，改名不能将旧快照写回。
        translation.targetLang = .ja
        translation.autoMergeLineBreaks = true
        translation.activeProfileID = second.id
        translation.compareProfileIDs = [second.id, profile.id]
        settings.nameField.stringValue = "Renamed fixture"
        settings.controlTextDidEndEditing(Notification(name: NSText.didEndEditingNotification, object: settings.nameField))
        settings.switchTab(.ocrAndLatex)
        expectEvents(["translation"], 1, "Editing a service must save and notify once")
        expect(translation.targetLang == .ja && translation.autoMergeLineBreaks &&
               translation.activeProfileID == second.id && translation.compareProfileIDs == [second.id, profile.id],
               "Renaming a profile must preserve changes from another window")
        expect(translation.profiles[0].name == "Renamed fixture" && translation.profiles[0].apiKey == profile.apiKey,
               "Renaming must preserve the original credential")

        settings.ocrLatex.ocrVisionModelField?.stringValue = "fixture-model"
        settings.switchTab(.general)
        settings.windowDidResignKey(event)
        expect(ocr.visionModelOverride == "fixture-model", "Leaving the OCR tab must commit its active field")
        expectEvents(["ocr.file"], 1, "An OCR edit must not write translation or LaTeX")

        settings.switchTab(.ocrAndLatex)
        settings.ocrLatex.ocrVisionModelField?.stringValue = "second-model"
        settings.ocrLatex.latexVisionModelField?.stringValue = "formula-model"
        settings.switchTab(.general)
        expectEvents(["ocr.file", "latex.file"], 1, "One form commit must coalesce two changed domains into one notification")

        failTranslation = true
        expect(!settings.changeCredentialStorage(to: true) && !translation.preferKeychainStorage &&
               !settings.keychainSwitch.isOn && settings.footerTipLabel.stringValue == L("自动保存"),
               "A rejected storage change must reset the switch and the draft")
        expectEvents(["translation"], 0, "A rejected storage change must not migrate OCR or LaTeX")
        failTranslation = false
        readModes.removeAll()
        failOCR = true
        expect(!settings.changeCredentialStorage(to: true), "Partial migration must be reported")
        expect(readModes == [false, false] && translation.preferKeychainStorage, "Migration must read both domains in their original mode")
        expectEvents(["translation", "ocr.keychain", "latex.keychain"], 1, "Enabling keychain must migrate both domains")
        settings.isPinned = false
        expect(!settings.canAutoCloseSettings, "An unsaved OCR draft on an inactive tab must prevent automatic close")
        failOCR = false
        settings.windowDidResignKey(event)
        expectEvents(["ocr.keychain"], 1, "Retry only the recognition domain whose save failed")
        expect(settings.canAutoCloseSettings, "A successful retry must release the draft protection")
        readModes.removeAll()
        failOCR = true
        expect(!settings.changeCredentialStorage(to: false), "Failed migration out must be reported")
        expect(translation.preferKeychainStorage && readModes == [true, true], "Failed migration must keep the former read mode")
        expectEvents(["ocr.file", "latex.file", "latex.keychain"], 0, "A partial migration out must restore the previously committed domain")
        failOCR = false
        expect(settings.changeCredentialStorage(to: false), "Retry migration after restoring access")
        expectEvents(["ocr.file", "latex.file", "translation"], 1, "Disable vault reads after durable file writes")
        expect(!translation.preferKeychainStorage && ocr.baiduSecretKey == " fixture-ocr " && latex.simpleTexToken == " fixture-latex ",
               "Migrating both ways must preserve recognition credentials")
        settings.windowWillClose(event)
        expectEvents([], 0, "Closing after migration must not write again")

        // 下一组单服务用例不沿用上面的双引擎和默认服务。
        translation = TranslationSettingsConfig(profiles: [profile])
        // 每个入口各用一个新窗口。普通切页、权限通知都不能顺带构建或扫描别的页面。
        typealias Tab = TranslationSettingsWindow.SettingsTab
        for tab in Tab.allCases {
            let fresh = TranslationSettingsWindow()
            fresh.persistence = settings.persistence
            fresh.appConfigProvider = { appConfig }
            var scans = 0
            fresh.onBeginHotKeyRecording = { scans += 1 }
            fresh.prepareToShow(tab: tab)
            guard let first = fresh.loadedPages[tab], let win = fresh.window else {
                failures.append("Missing settings page for direct entry to \(tab)"); continue
            }
            expect(fresh.loadedPages.count == 1 && !first.isHidden && first.window === win
                   && fresh.tabSegment.selectedIndex == tab.rawValue, "Direct entry must mount only \(tab)")
            expect(scans == (tab == .shortcuts ? 1 : 0), "Scan shortcuts only on entry to Shortcuts")
            fresh.refreshOCRAndLatexUI()  // 模拟权限通知
            expect(fresh.ocrLatex.hasLoadedConfigs == (tab == .ocrAndLatex), "Load recognition settings only on the OCR tab")
            switch tab {
            case .general:
                var active = false, retries = 0
                fresh.isPriorityTapActiveProvider = { active }
                fresh.onReapplyHotKeys = { active = true; retries += 1 }
                appConfig.hotKeysEnabled = true; appConfig.forcePriorityHotKeys = true
                fresh.refreshPermissionsRows(accessibilityGranted: false)
                expect(retries == 0, "Wait for Accessibility permission before retrying priority hotkeys")
                fresh.refreshPermissionsRows(accessibilityGranted: true)
                fresh.refreshPermissionsRows(accessibilityGranted: true)
                expect(retries == 1 && scans == 0 && fresh.hotKeyEnableSwitch == nil,
                       "Recover priority hotkeys without building or scanning the Shortcuts tab")
                appConfig.hotKeysEnabled = false; appConfig.forcePriorityHotKeys = false
            case .shortcuts:
                expect(fresh.hotKeyEnableSwitch?.isOn == false, "Direct Shortcuts entry must show the configured switch")
                fresh.switchShortcutSubMode(1)
            case .ocrAndLatex:
                expect(fresh.ocrLatex.ocrVisionModelField?.stringValue == ocr.visionModelOverride,
                       "Direct OCR entry must load the configured model")
            case .translation:
                expect(fresh.apiKeySecureField?.stringValue == profile.apiKey && fresh.removeBtn?.isEnabled == false,
                       "Direct Models entry must show the selected profile and protect the last service")
            }

            win.setContentSize(TranslationSettingsWindow.minWindowSize)
            let next: Tab = tab == .general ? .translation : .general
            fresh.switchTab(next)
            let compactFrame = TranslationSettingsWindow.pageFrame(for: TranslationSettingsWindow.minWindowSize)
            expect(first.isHidden && fresh.loadedPages[next]?.frame == compactFrame, "First visit after resizing must fit the window")
            if tab == .shortcuts {
                let previousScans = scans
                fresh.shortcutAudit.snapshot = .empty
                fresh.refreshPermissionsRows(accessibilityGranted: true)
                expect(scans == previousScans, "Permission updates must not rescan a hidden Shortcuts tab")
            }
            fresh.switchTab(tab)
            expect(fresh.loadedPages.count == 2 && fresh.loadedPages[tab] === first && !first.isHidden
                   && fresh.loadedPages[next]?.isHidden == true, "Revisiting \(tab) must reuse its page")
            if tab == .shortcuts {
                expect(fresh.shortcutModeSegment?.selectedIndex == 1, "Keep the shortcut subpage on return")
                fresh.switchTab(.ocrAndLatex)
                let previousScans = scans
                fresh.ocrLatex.textTransHotKeyBtn?.onClick?()
                expect(fresh.activeTab == .shortcuts && fresh.shortcutModeSegment.selectedIndex == 0 && !fresh.globalShortcutsBox.isHidden,
                       "The text translation shortcut link must open Global Hotkeys")
                if let pill = fresh.hotKeyPills[.textTranslate] {
                    expect(pill.visibleRect.contains(pill.bounds), "Reveal the text translation hotkey in the scroll viewport")
                } else { failures.append("Missing text translation hotkey") }
                expect(scans == previousScans + 1, "The shortcut link must scan only once")
            }
            expectEvents([], 0, "Direct entry and navigation must not write settings")

            if tab == .translation { fresh.nameField.stringValue = "Close fixture" }
            if tab == .ocrAndLatex { fresh.ocrLatex.ocrVisionModelField?.stringValue = "close-fixture" }
            fresh.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: win))
            switch tab {
            case .translation:
                expect(translation.profiles.first?.name == "Close fixture", "Closing Models must commit the active field")
                expectEvents(["translation"], 1, "Save only the edited service on close")
            case .ocrAndLatex:
                expect(ocr.visionModelOverride == "close-fixture", "Closing OCR must commit the active field")
                expectEvents(["ocr.file"], 1, "Save only the edited recognition config on close")
            default: expectEvents([], 0, "Closing an unedited tab must not write settings")
            }
        }

        // 没打开过「模型与服务」页就在「识字与翻译」页换默认翻译引擎：服务列表还没建，不能崩溃，也不能顺带建页
        var engines = [TranslationProviderProfile.makePreset(.openAICompatible), TranslationProviderProfile.makePreset(.openAICompatible)]
        for i in engines.indices { engines[i].isEnabled = true }
        var pickConfig = TranslationSettingsConfig(profiles: engines)
        let picker = TranslationSettingsWindow()
        picker.persistence = SettingsPersistence(
            loadTranslation: { pickConfig }, loadOCR: { ocr }, loadLatex: { latex },
            saveTranslation: { pickConfig = $0; return true },
            saveOCR: { _, _, _ in true }, saveLatex: { _, _, _ in true },
            notify: {}, saveWindowSize: { _ in })
        picker.appConfigProvider = { appConfig }
        picker.prepareToShow(tab: .ocrAndLatex)
        if picker.ocrLatex.transEnginePill?.onCustomClick != nil {
            picker.selectTranslationEngine(profileID: engines[1].id)
            expect(pickConfig.activeProfileID == engines[1].id && picker.loadedPages[.translation] == nil,
                   "Picking the default engine before opening Models must save it without building that tab")
            picker.switchTab(.translation)
            expect(picker.tableView?.selectedRow == 1, "Models must show the engine picked on the OCR tab")
        } else { failures.append("Missing default translation engine picker") }
        picker.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: picker.window))

        // 录入热键期间会临时挂起底层事件监听（tapActive = false），已获辅助功能权限时顶部不得误报「需要辅助功能权限」或弹出「去授权」
        var recCfg = AppConfig()
        recCfg.hotKeysEnabled = true
        recCfg.forcePriorityHotKeys = true
        var tapActive = true
        let recWin = TranslationSettingsWindow()
        recWin.persistence = settings.persistence
        recWin.appConfigProvider = { recCfg }
        recWin.isPriorityTapActiveProvider = { tapActive }
        recWin.onBeginHotKeyRecording = { tapActive = false }
        recWin.onEndHotKeyRecording = { tapActive = true }
        recWin.prepareToShow(tab: .shortcuts)
        recWin.hotKeyPills[.capture]?.onClick?()
        recWin.refreshShortcutsPageUI(accessibilityGranted: true)
        expect(recWin.isRecordingHotKey && !tapActive && recWin.shortcutAudit.priorityPermBtn?.isHidden == true,
               "Pausing priority tap for hotkey recording must not show false Accessibility warning when already granted")
        recWin.refreshShortcutsPageUI(accessibilityGranted: false)
        if let permBtn = recWin.shortcutAudit.priorityPermBtn, let statusLbl = recWin.shortcutAudit.priorityStatusLabel {
            expect(!permBtn.isHidden && statusLbl.frame.maxX <= permBtn.frame.minX,
                   "Missing Accessibility must still show authorize button without overlapping status text")
        } else { failures.append("Missing priority takeover status controls") }
        var committed = false
        recWin.shortcutAudit.pendingSingleCommit = { committed = true }
        recWin.isPinned = true
        recWin.windowDidResignKey(event)
        expect(!recWin.isRecordingHotKey && tapActive && !committed && recWin.shortcutAudit.pendingSingleCommit == nil,
               "Losing focus must discard an unfinished shortcut and restore global hotkeys even when pinned")
        recWin.switchShortcutSubMode(1)
        recWin.canvasKeyPills.values.first?.onClick?()
        expect(recWin.isRecordingHotKey, "Missing canvas shortcut recording fixture")
        recWin.windowDidResignKey(event)
        expect(!recWin.isRecordingHotKey && tapActive, "Losing focus must also end canvas shortcut recording")
        recWin.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: recWin.window))
        failures += auditAppSwitch()
        return failures
    }

    /// 只给离屏测试进程发送应用通知。失去键盘焦点与离开应用要分开测试。
    private static func auditAppSwitch() -> [String] {
        let settings = TranslationSettingsWindow()
        var saved = TranslationSettingsConfig(profiles: [.makePreset(.openAICompatible)])
        var allowSave = false, writes = 0, closes = 0
        var config = AppConfig()
        settings.appConfigProvider = { config }
        settings.onAppConfigMutated = { $0(&config) }
        settings.persistence = SettingsPersistence(
            loadTranslation: { saved }, loadOCR: { OCRRecognitionConfig() }, loadLatex: { LatexRecognitionConfig() },
            saveTranslation: { value in
                writes += 1
                guard allowSave else { return false }
                saved = value
                return true
            },
            saveOCR: { _, _, _ in true }, saveLatex: { _, _, _ in true }, notify: {}, saveWindowSize: { _ in })
        settings.persistence.saveApp = { _ in allowSave }
        settings.onWindowClosed = { closes += 1 }
        settings.prepareToShow(tab: .translation)
        guard let win = settings.window else { return ["Missing settings focus fixture"] }
        defer { if win.isVisible { win.close() } }
        win.alphaValue = 0
        win.ignoresMouseEvents = true
        win.setFrameOrigin(NSPoint(x: (NSScreen.screens.map(\.frame.minX).min() ?? 0) - win.frame.width - 10, y: 0))
        win.orderFront(nil)
        settings.isPinned = false
        settings.syncPinButtonAndWindowLevel()
        guard settings.topPinBtn.style == .ghost, settings.topPinBtn.symbolName == "pin" else {
            return ["Settings must show a borderless pin when unpinned"]
        }
        let center = NotificationCenter.default
        let lostKey = Notification(name: NSWindow.didResignKeyNotification, object: win)
        func leave() { center.post(name: NSApplication.didResignActiveNotification, object: NSApp) }
        func reenter() { center.post(name: NSApplication.didBecomeActiveNotification, object: NSApp) }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.22)) }

        settings.windowDidResignKey(lostKey)
        settle()
        guard win.isVisible, closes == 0, writes == 0 else { return ["Internal focus change must keep Settings open"] }
        settings.switchTab(.general)
        guard let field = settings.modeControls.extra.filenameField, win.makeFirstResponder(field),
              let editor = field.currentEditor() as? NSTextView else { return ["Missing filename field editor"] }
        editor.string = "fixture-{date}"
        editor.didChangeText()
        settings.windowDidResignKey(lostKey)
        guard config.filenameTemplate == "fixture-{date}" else { return ["Losing focus must commit an active filename edit"] }
        settings.switchTab(.translation)
        settings.nameField.stringValue = "Pending fixture"
        settings.windowDidResignKey(lostKey)
        leave()
        settle()
        guard !settings.canAutoCloseSettings, closes == 0, writes == 1, settings.footerTipLabel.stringValue == L("未保存"),
              settings.draft.profiles.first?.name == "Pending fixture" else { return ["Failed save lost the settings draft"] }
        reenter()
        settings.appConfigSaveFailed = true
        allowSave = true
        settings.windowDidResignKey(lostKey)
        guard settings.canAutoCloseSettings, !settings.appConfigSaveFailed, writes == 2, settings.footerTipLabel.stringValue == L("自动保存"),
              saved.profiles.first?.name == "Pending fixture" else { return ["Failed settings retry"] }
        settings.appConfigSaveFailed = true
        allowSave = false
        settings.windowDidResignKey(lostKey)
        guard !settings.canAutoCloseSettings else { return ["Unsaved general settings must prevent automatic close"] }
        allowSave = true
        settings.windowDidResignKey(lostKey)

        leave()
        reenter()
        settle()
        guard closes == 0 else { return ["Returning immediately must cancel automatic close"] }
        leave()
        settings.isPinned = true
        settings.syncPinButtonAndWindowLevel()
        settle()
        guard closes == 0, settings.topPinBtn.symbolName == "pin.fill", settings.topPinBtn.style == .accent else {
            return ["Pinning must highlight the pin and cancel a pending close"]
        }
        reenter()
        settings.isPinned = false
        settings.syncPinButtonAndWindowLevel()
        settings.autoClose.keepOpenForExternalAction()
        leave()
        settle()
        guard closes == 0 else { return ["Opening a key or permission page closed Settings"] }
        reenter()
        leave()
        let deadline = Date().addingTimeInterval(1)
        while closes == 0 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        guard closes == 1, !win.isVisible, writes == 2 else { return ["Settings must close exactly once after a normal app switch"] }
        return []
    }
}
#endif

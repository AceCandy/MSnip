import AppKit
import Foundation
import MSnipCore

/// 通用设置页控件盒
@MainActor
final class GeneralModeControls {
    var exportFmtPill: GeekDropdownPill?; var export1xSwitch: GeekToggleSwitch?; var terminalAdaptSwitch: GeekToggleSwitch?
    var appearanceSegment: GeekSegmentControl?; var surfaceStyleSegment: GeekSegmentControl?
    var languagePill: GeekDropdownPill?; var themeToggleBtn: GeekButton?
    var gifPresetSegment: GeekSegmentControl?; var mp4ResSegment: GeekSegmentControl?
    var mp4FpsSegment: GeekSegmentControl?; var mp4AudioModeSegment: GeekSegmentControl?
    var recordCursorSwitch: GeekToggleSwitch?; var recordAudioSwitch: GeekToggleSwitch?; var recordMicSwitch: GeekToggleSwitch?
    var recCard: GeekCardView?; var mp4AudioModeRow: GeekFlippedView?; var belowRecContainer: GeekFlippedView?
    var extra = GeneralExtraControls()
}

/// 设置窗口「通用」标签页（基础设置、识字与翻译面板模式、导出格式与钥匙串密钥加密、系统权限状态）
extension TranslationSettingsWindow {
    func buildGeneralPage(in page: GeekFlippedView) {
        let cardX: CGFloat = 28, cardW = page.bounds.width - 56, insetX: CGFloat = 16
        let rowH: CGFloat = 44, segH: CGFloat = 28, segY: CGFloat = 8, sectionGap: CGFloat = 20

        let scroll = NSScrollView(frame: page.bounds)
        scroll.autoresizingMask = [.width, .height]
        configureVerticalScroll(scroll)
        let content = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: 860))
        content.autoresizingMask = [.width]
        scroll.documentView = content; page.addSubview(scroll)
        var y: CGFloat = 18

        // 1) 系统权限（2 行，置顶方便一眼确认录屏与辅助功能状态）
        let permCard = makeSettingsCard(title: L("系统权限"), rows: 2, y: y, cardX: cardX, cardW: cardW, in: content)

        screenPermRow = GeekCustomDrawView(frame: NSRect(x: insetX, y: 0, width: cardW - insetX * 2, height: rowH), flipped: true)
        screenPermRow.autoresizingMask = [.width]
        permCard.addSubview(screenPermRow)
        screenPermBtn = GeekButton(title: L("前往开启"), style: .accent)
        screenPermBtn.frame = NSRect(x: cardW - insetX - 84, y: segY, width: 84, height: segH)
        screenPermBtn.autoresizingMask = [.minXMargin]
        screenPermBtn.onClick = { [weak self] in self?.onOpenPermissionGuide?(.screenRecording) }
        permCard.addSubview(screenPermBtn)

        permCard.addHairline(atY: rowH)
        axPermRow = GeekCustomDrawView(frame: NSRect(x: insetX, y: rowH, width: cardW - insetX * 2, height: rowH), flipped: true)
        axPermRow.autoresizingMask = [.width]
        axPermRow.toolTip = L("用于窗口与控件自动吸附、选区读取与划词工具条、译文一键回填，以及编辑器内置终端粘贴适配")
        permCard.addSubview(axPermRow)
        axPermBtn = GeekButton(title: L("前往开启"), style: .subtle)
        axPermBtn.frame = NSRect(x: cardW - insetX - 84, y: rowH + segY, width: 84, height: segH)
        axPermBtn.autoresizingMask = [.minXMargin]
        axPermBtn.onClick = { [weak self] in self?.onOpenPermissionGuide?(.accessibility) }
        permCard.addSubview(axPermBtn)

        // 2) 基础（8 行：外观模式、界面质感、自动识别、界面语言、开机自启、菜单栏图标、快捷键提示、保存位置）
        y = permCard.frame.maxY + sectionGap
        let baseCard = makeSettingsCard(title: L("基础"), rows: 8, y: y, cardX: cardX, cardW: cardW, in: content)

        modeControls.appearanceSegment = addSegmentRow(
            L("外观模式"), row: 0, width: 276, items: AppAppearanceMode.allCases.map(\.title),
            symbols: ["circle.lefthalf.filled", "sun.max", "moon"], selectedIndex: 2,
            tip: L("切换全应用窗口、悬浮通知与暂存架的外观主题（也可点击右上角一键切换）"), in: baseCard
        ) { [weak self] idx in
            guard AppAppearanceMode.allCases.indices.contains(idx) else { return }
            self?.applyAppearanceMode(AppAppearanceMode.allCases[idx], persist: true)
        }
        modeControls.surfaceStyleSegment = addSegmentRow(
            L("界面质感"), row: 1, width: 276, items: AppSurfaceStyle.allCases.map(\.title), selectedIndex: 0,
            tip: L("经典：纯色与烤瓷高对比界面；磨砂：微颗粒亚克力毛玻璃（全系统一致）；液态玻璃：macOS 26+ 原生折射玻璃，旧系统自动回退晶透磨砂（系统开启「降低透明度」时自动退回经典）"), in: baseCard
        ) { [weak self] idx in
            guard AppSurfaceStyle.allCases.indices.contains(idx) else { return }
            self?.applySurfaceStyle(AppSurfaceStyle.allCases[idx], persist: true)
        }
        autoSnapSegment = addSegmentRow(
            L("截图时自动识别"), row: 2, width: 276, items: [L("关闭"), L("仅窗口"), L("窗口与控件")],
            selectedIndex: AutoSnapMode.windowAndControls.rawValue,
            tip: L("「仅窗口」忽略窗口内的按钮和面板。三种模式都能拖拽框选。截图时按「开 / 关自动识别」（默认 U）可临时切换。"),
            in: baseCard, onSelect: bindIndexedConfig { cfg, idx in
                guard let mode = AutoSnapMode(rawValue: idx), cfg.autoSnapMode != mode else { return false }
                cfg.autoSnapMode = mode; return true
            }
        )
        modeControls.languagePill = addDropdownRow(
            L("界面语言"), row: 3, width: 160, symbol: "globe", items: MSnipInterfaceLanguage.allCases.map(\.nativeName),
            tip: L("切换 MSnip 的界面语言（重启后生效）；「跟随系统」时按 macOS 首选语言自动选择"), in: baseCard
        ) { idx in
            let all = MSnipInterfaceLanguage.allCases
            guard all.indices.contains(idx), all[idx] != MSnipInterfaceLanguage.current() else { return }
            MSnipInterfaceLanguage.apply(all[idx])
            ToastHUD.show(message: L("界面语言将在重启 MSnip 后切换"), actionTitle: L("立即重启 ›"), essential: true) {
                MSnipRelauncher.relaunch(arguments: ["--settings"])
            }
        }
        loginSwitch = addSwitchRow(L("开机自动启动"), row: 4, in: baseCard) { on in _ = LaunchAtLoginManager.setEnabled(on) }
        menuBarIconSwitch = addBoolSwitchRow(
            L("在菜单栏中显示"), row: 5, isOn: true,
            tip: L("隐藏后快捷键仍然有效；在启动台或访达中再次打开 MSnip 即可回到设置"), in: baseCard, \.showMenuBarIcon
        )
        tipsSwitch = addBoolSwitchRow(L("截图时显示快捷键提示"), row: 6, in: baseCard, \.showShortcutTips)

        baseCard.addHairline(atY: rowH * 7)
        addRowLabel(L("截图保存位置"), y: rowH * 7, height: rowH, in: baseCard)
        let chooseBtn = GeekButton(title: L("更改"), style: .subtle)
        let openDirBtn = GeekButton(title: L("打开"), style: .subtle)
        let openW = openDirBtn.widthFitting(atLeast: 56), chooseW = chooseBtn.widthFitting(atLeast: 56)
        let openX = cardW - insetX - openW
        let chooseX = openX - 8 - chooseW
        saveDirPathLabel = .msnipLabel("~/Pictures/MSnip", size: 12.0, color: GeekTheme.inkSecondary, align: .right, mono: true, truncate: .byTruncatingMiddle)
        saveDirPathLabel.usesSingleLineMode = true
        saveDirPathLabel.cell?.truncatesLastVisibleLine = true
        saveDirPathLabel.toolTip = "~/Pictures/MSnip"
        GeekTheme.placeCentered(saveDirPathLabel, x: 124, width: max(80, chooseX - 124 - 14), centerY: rowH * 7 + rowH * 0.5)
        saveDirPathLabel.autoresizingMask = [.width]
        baseCard.addSubview(saveDirPathLabel)

        chooseBtn.frame = NSRect(x: chooseX, y: rowH * 7 + segY, width: chooseW, height: segH)
        chooseBtn.autoresizingMask = [.minXMargin]
        chooseBtn.onClick = { [weak self] in self?.chooseQuickSaveDirectory() }
        baseCard.addSubview(chooseBtn)

        openDirBtn.frame = NSRect(x: openX, y: rowH * 7 + segY, width: openW, height: segH)
        openDirBtn.autoresizingMask = [.minXMargin]
        openDirBtn.onClick = { [weak self] in
            NSWorkspace.shared.open(ClipboardAndSave.resolveQuickSaveDirectory(preferred: self?.appConfigProvider?().lastSaveDirectory))
        }
        baseCard.addSubview(openDirBtn)

        // 3) 格式与安全（4 行；识字、公式与翻译偏好已统一收口至「识字与翻译」标签页。
        // 取色格式在截图放大镜里按 Tab 切换、录屏格式在录屏控制栏切换，都会记住上次的选择，这里不再重复）
        y = baseCard.frame.maxY + sectionGap
        let fmtCard = makeSettingsCard(title: L("格式与安全"), rows: 4, y: y, cardX: cardX, cardW: cardW, in: content)

        let supportedFmts = CaptureExportFormat.supportedFormats
        modeControls.exportFmtPill = addDropdownRow(
            L("截图保存格式"), row: 0, width: 276, symbol: "photo", items: supportedFmts.map(\.menuTitle),
            tip: L("快存与另存为的默认图片格式（按当前 macOS 原生硬件编码能力自动列出支持格式，低版本系统安全兼容）"), in: fmtCard,
            onSelect: bindIndexedConfig({ cfg, idx in
                let list = CaptureExportFormat.supportedFormats
                guard list.indices.contains(idx) else { return false }
                cfg.exportImageFormat = list[idx]; return true
            }, after: { $0.updateFilenamePreview() })
        )

        modeControls.export1xSwitch = addBoolSwitchRow(
            L("高分屏保存缩为标准尺寸"), row: 1,
            tip: L("仅对保存的图片文件生效：在 Retina 高分屏（2×）上自动缩为 1× 标准尺寸，避免发文档或网页时大一倍并减小体积；普通 1080p 屏与剪贴板原图不受影响"),
            in: fmtCard, \.exportAt1xScale
        )
        modeControls.terminalAdaptSwitch = addBoolSwitchRow(
            L("终端、编辑器与访达粘贴适配"), row: 2, isOn: true,
            tip: L("开启后，独立终端自动粘贴临时 PNG 路径，访达自动粘贴文件；主流编辑器内置终端按 ⌘V 自动适配路径，切回 AI 聊天框/Markdown/微信/浏览器自动保持纯净图像（编辑器自动感应需开启辅助功能；截图时也可按 ⇧⌘C 或 ⌥↩ 强制带路径复制）"),
            in: fmtCard, \.terminalPasteAdaptEnabled
        )
        let kcTip = CredentialVault.hasStableCodeSignature()
            ? L("将翻译与公式 API 密钥存入 macOS 登录钥匙串，本地 JSON 自动脱敏留空")
            : L("将密钥转存至系统钥匙串（提示：建议先运行 scripts/setup-cert.sh 配置固定证书以免升级弹窗）")
        keychainSwitch = addSwitchRow(L("钥匙串加密存储 API 密钥"), row: 3, tip: kcTip, in: fmtCard) { [weak self] on in
            guard let self else { return }
            let saved = self.withAutoCloseSuppressed { self.changeCredentialStorage(to: on) }
            if !saved {
                ToastHUD.show(message: L("密钥存储方式未完全切换"), subtitle: L("请检查钥匙串和配置目录的访问权限"), essential: true)
            }
        }

        let bottomY = appendRecordingAndBackupCards(in: content, startY: fmtCard.frame.maxY + sectionGap, cardX: cardX, cardW: cardW)
        content.frame.size.height = bottomY + 24
    }

    func refreshGeneralPageUI() {
        guard loginSwitch != nil else { return }
        let cfg = appConfigProvider?() ?? AppConfig()
        modeControls.appearanceSegment?.selectedIndex = AppAppearanceMode.allCases.firstIndex(of: appConfigProvider?().appearanceMode ?? GeekTheme.currentMode) ?? 0
        modeControls.surfaceStyleSegment?.selectedIndex = AppSurfaceStyle.allCases.firstIndex(of: appConfigProvider?().surfaceStyle ?? GeekTheme.currentSurfaceStyle) ?? 0
        LaunchAtLoginManager.refreshCache()
        loginSwitch.isOn = LaunchAtLoginManager.isEnabled
        menuBarIconSwitch?.isOn = cfg.showMenuBarIcon
        tipsSwitch.isOn = cfg.showShortcutTips
        autoSnapSegment.selectedIndex = cfg.autoSnapMode.rawValue
        modeControls.languagePill?.selectedIndex = MSnipInterfaceLanguage.allCases.firstIndex(of: .current()) ?? 0
        keychainSwitch?.isOn = draft.preferKeychainStorage
        let supportedFmts = CaptureExportFormat.supportedFormats
        let resolvedFmt = cfg.exportImageFormat.resolvedForCurrentOS
        if let eIdx = supportedFmts.firstIndex(of: resolvedFmt) { modeControls.exportFmtPill?.selectedIndex = eIdx }
        modeControls.export1xSwitch?.isOn = cfg.exportAt1xScale
        modeControls.terminalAdaptSwitch?.isOn = cfg.terminalPasteAdaptEnabled
        let resolvedDir = ClipboardAndSave.resolveQuickSaveDirectory(preferred: cfg.lastSaveDirectory).path
        saveDirPathLabel.stringValue = resolvedDir.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        saveDirPathLabel.toolTip = resolvedDir

        refreshRecordingControlsUI(with: cfg)
    }

    func refreshPermissionsRows(accessibilityGranted: Bool = RegionDetector.checkAccessibilityPermission(prompt: false)) {
        if activeTab == .shortcuts {
            if !isRecordingHotKey { refreshShortcutsPageUI(accessibilityGranted: accessibilityGranted) }
            return
        }
        retryPriorityHotKeysIfNeeded(with: appConfigProvider?() ?? AppConfig(), accessibilityGranted: accessibilityGranted)
        guard activeTab == .general, screenPermRow != nil else { return }
        let scrOK = ScreenCapturer.runtimeVerifiedAccess || CGPreflightScreenCaptureAccess()
        GeekDotLabel.update(screenPermRow, dotColor: scrOK ? GeekTheme.emerald : GeekTheme.amber, text: L("屏幕录制"), detail: scrOK ? L("已授权") : "")
        screenPermBtn.isHidden = scrOK

        GeekDotLabel.update(axPermRow, dotColor: accessibilityGranted ? GeekTheme.emerald : GeekTheme.inkMuted, text: L("辅助功能"), detail: accessibilityGranted ? L("已授权") : "")
        axPermBtn.isHidden = accessibilityGranted
    }

    func chooseQuickSaveDirectory() {
        let pickedURL: URL? = withAutoCloseSuppressed {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false; panel.prompt = L("设为保存目录")
            panel.directoryURL = ClipboardAndSave.resolveQuickSaveDirectory(preferred: appConfigProvider?().lastSaveDirectory)
            return panel.runModal() == .OK ? panel.url : nil
        }
        guard let url = pickedURL else { return }
        onAppConfigMutated? { $0.lastSaveDirectory = url.path }
        refreshGeneralPageUI()
    }

    @inline(never) func addSectionHeader(_ text: String, x: CGFloat, y: CGFloat, in parent: NSView) {
        let lbl = NSTextField.msnipLabel(text, size: 12.0, weight: .semibold, color: GeekTheme.inkSecondary)
        lbl.sizeToFit()
        GeekTheme.placeCentered(lbl, x: x, width: max(180, ceil(lbl.frame.width) + 4), centerY: y + 8.0)
        parent.addSubview(lbl)
    }

    @inline(never) func addRowLabel(_ text: String, y: CGFloat, height: CGFloat, in card: NSView, toolTip: String? = nil) {
        let lbl = NSTextField.msnipLabel(text, size: 13.5, color: GeekTheme.inkPrimary); lbl.sizeToFit()
        lbl.toolTip = toolTip
        GeekTheme.placeCentered(lbl, x: 16, width: lbl.frame.width + 6, centerY: y + height * 0.5)
        card.addSubview(lbl)
    }

    @inline(never)
    func makeSettingsCard(title: String, rows: Int, y: CGFloat, cardX: CGFloat, cardW: CGFloat, in content: NSView) -> GeekCardView {
        addSectionHeader(title, x: cardX + 16, y: y, in: content)
        let card = GeekSurfaceView.card(frame: NSRect(x: cardX, y: y + 24, width: cardW, height: 44 * CGFloat(rows)))
        card.autoresizingMask = [.width]
        content.addSubview(card)
        return card
    }

    @inline(never)
    func addDynamicSectionCard(
        title: String, rows: Int, cardX: CGFloat, cardW: CGFloat, headerX: CGFloat, in content: NSView
    ) -> (NSTextField, GeekCardView) {
        let hdr = NSTextField.msnipLabel(title, size: 12.0, weight: .semibold, color: GeekTheme.inkSecondary)
        GeekTheme.placeCentered(hdr, x: headerX, width: 180, centerY: 0)
        content.addSubview(hdr)
        let card = GeekSurfaceView.card(frame: NSRect(x: cardX, y: 0, width: cardW, height: 44 * CGFloat(rows)))
        card.autoresizingMask = [.width]
        content.addSubview(card)
        return (hdr, card)
    }

    @inline(never)
    func addCustomDropdownRow(
        _ title: String, row: Int, width: CGFloat, symbol: String? = nil,
        displayTitle: String? = nil, tip: String? = nil, in card: GeekCardView,
        onCustomClick: @escaping (NSView) -> Void
    ) -> GeekDropdownPill {
        let y = 44 * CGFloat(row)
        if row > 0 { card.addHairline(atY: y) }
        addRowLabel(title, y: y, height: 44, in: card, toolTip: tip)
        let pill = GeekDropdownPill(symbol: symbol, items: [])
        pill.helpText = tip
        if let displayTitle { pill.customDisplayTitle = displayTitle }
        pill.frame = NSRect(x: card.bounds.width - 16 - width, y: y + 8, width: width, height: 28)
        pill.autoresizingMask = [.minXMargin]
        pill.onCustomClick = onCustomClick
        card.addSubview(pill)
        return pill
    }

    @inline(never)
    func bindBoolConfig(
        _ keyPath: WritableKeyPath<AppConfig, Bool>,
        after: (@MainActor (TranslationSettingsWindow) -> Void)? = nil
    ) -> (Bool) -> Void {
        { [weak self] on in
            guard let self else { return }
            self.onAppConfigMutated? { $0[keyPath: keyPath] = on }
            after?(self)
        }
    }

    @inline(never)
    func bindIndexedConfig(
        _ apply: @escaping (inout AppConfig, Int) -> Bool,
        after: (@MainActor (TranslationSettingsWindow) -> Void)? = nil
    ) -> (Int) -> Void {
        { [weak self] idx in
            guard let self else { return }
            if var probe = self.appConfigProvider?(), !apply(&probe, idx) { return }
            self.onAppConfigMutated? { _ = apply(&$0, idx) }
            after?(self)
        }
    }

    @inline(never)
    func addDynSegmentRow(
        _ title: String, cardW: CGFloat, width: CGFloat = 276, items: [String], tip: String? = nil,
        in card: GeekCardView, onSelect: @escaping (Int) -> Void
    ) -> (GeekFlippedView, GeekSegmentControl) {
        let row = makeOCRLatexDynRow(title, cardW: cardW, in: card, tip: tip)
        let seg = GeekSegmentControl(items: items, selectedIndex: 0)
        seg.frame = NSRect(x: cardW - 16 - width, y: 8, width: width, height: 28)
        seg.autoresizingMask = [.minXMargin]
        seg.toolTip = tip
        seg.onSelect = onSelect
        row.addSubview(seg)
        return (row, seg)
    }

    @inline(never)
    func addBoolSwitchRow(
        _ title: String, row: Int, isOn: Bool = false, tip: String? = nil, in card: GeekCardView,
        _ keyPath: WritableKeyPath<AppConfig, Bool>
    ) -> GeekToggleSwitch {
        addSwitchRow(title, row: row, isOn: isOn, tip: tip, in: card, onToggle: bindBoolConfig(keyPath))
    }

    @inline(never)
    func addDynSwitchRow(
        _ title: String, cardW: CGFloat, isOn: Bool = true, tip: String? = nil, in card: GeekCardView,
        onToggle: @escaping (Bool) -> Void
    ) -> (GeekFlippedView, GeekToggleSwitch) {
        let row = makeOCRLatexDynRow(title, cardW: cardW, in: card, tip: tip)
        let sw = GeekToggleSwitch(isOn: isOn)
        sw.toolTip = tip
        sw.frame = NSRect(x: cardW - 16 - 38, y: 11, width: 38, height: 22)
        sw.autoresizingMask = [.minXMargin]
        sw.onToggle = onToggle
        row.addSubview(sw)
        return (row, sw)
    }

    @inline(never)
    func addSwitchRow(
        _ title: String, row: Int, isOn: Bool = false, tip: String? = nil, in card: GeekCardView,
        onToggle: @escaping (Bool) -> Void
    ) -> GeekToggleSwitch {
        let y = 44 * CGFloat(row)
        if row > 0 { card.addHairline(atY: y) }
        addRowLabel(title, y: y, height: 44, in: card, toolTip: tip)
        let sw = GeekToggleSwitch(isOn: isOn)
        sw.toolTip = tip
        sw.frame = NSRect(x: card.bounds.width - 16 - 38, y: y + 11, width: 38, height: 22)
        sw.autoresizingMask = [.minXMargin]
        sw.onToggle = onToggle
        card.addSubview(sw)
        return sw
    }

    @inline(never)
    func addSegmentRow(
        _ title: String, row: Int, width: CGFloat, items: [String], symbols: [String]? = nil,
        selectedIndex: Int = 0, mono: Bool = false, tip: String? = nil, in card: GeekCardView,
        onSelect: @escaping (Int) -> Void
    ) -> GeekSegmentControl {
        let y = 44 * CGFloat(row)
        if row > 0 { card.addHairline(atY: y) }
        addRowLabel(title, y: y, height: 44, in: card, toolTip: tip)
        let seg = GeekSegmentControl(items: items, symbols: symbols, selectedIndex: selectedIndex, mono: mono)
        seg.toolTip = tip
        seg.frame = NSRect(x: card.bounds.width - 16 - width, y: y + 8, width: width, height: 28)
        seg.autoresizingMask = [.minXMargin]
        seg.onSelect = onSelect
        card.addSubview(seg)
        return seg
    }

    @inline(never)
    func addDropdownRow(
        _ title: String, row: Int, width: CGFloat, symbol: String? = nil, items: [String],
        selectedIndex: Int = 0, tip: String? = nil, in card: GeekCardView,
        onSelect: @escaping (Int) -> Void
    ) -> GeekDropdownPill {
        let y = 44 * CGFloat(row)
        if row > 0 { card.addHairline(atY: y) }
        addRowLabel(title, y: y, height: 44, in: card, toolTip: tip)
        let pill = GeekDropdownPill(symbol: symbol, items: items, selectedIndex: selectedIndex)
        pill.helpText = tip
        pill.frame = NSRect(x: card.bounds.width - 16 - width, y: y + 8, width: width, height: 28)
        pill.autoresizingMask = [.minXMargin]
        pill.onSelect = onSelect
        card.addSubview(pill)
        return pill
    }

    func revealConfigDirectory() {
        flushActiveSettingsPage()
        if !FileManager.default.fileExists(atPath: AppConfig.configURL.path) { appConfigProvider?().save() }
        NSWorkspace.shared.open(AppConfig.configURL.deletingLastPathComponent())
    }
}

// MARK: - 录屏参数、导出美化与配置迁移

/// 通用页新增导出美化与反馈控件盒
@MainActor
struct GeneralExtraControls {
    var quickAccessModeSeg: GeekSegmentControl?
    var toastDurationStepper: GeekNumericStepper?
    var historyLimitStepper: GeekNumericStepper?
    var filenameField: NSTextField?
    var filenamePreviewLabel: NSTextField?
    var pinGlowSlider: GeekProgressSlider?
    var shelfTriggerSeg: GeekSegmentControl?
    var shelfTriggerZoneSeg: GeekSegmentControl?
    var autoAddScreenshotsToShelfSwitch: GeekToggleSwitch?
}

/// 设置「通用」页扩展：录屏参数卡片 + 导出美化/命名/反馈卡片 + 配置迁移与诊断卡片
extension TranslationSettingsWindow {
    func appendRecordingAndBackupCards(in content: GeekFlippedView, startY: CGFloat, cardX: CGFloat, cardW: CGFloat) -> CGFloat {
        let insetX: CGFloat = 16, rowH: CGFloat = 44, segH: CGFloat = 28, segY: CGFloat = 8, sectionGap: CGFloat = 20

        // 1) 录屏参数（默认 6 行，同时开启系统音频与麦克风时展开第 7 行「MP4 双路音频」）
        let recCard = makeSettingsCard(title: L("录屏参数"), rows: 7, y: startY, cardX: cardX, cardW: cardW, in: content)
        modeControls.recCard = recCard

        modeControls.gifPresetSegment = addSegmentRow(
            L("GIF 清晰度与帧率"), row: 0, width: 276,
            items: [L("轻巧·720px"), L("标准·960px"), L("高清·1280px")], selectedIndex: 1, mono: true,
            tip: L("轻巧：10fps · 最长边 ≤720px｜标准：12fps · 最长边 ≤960px（默认）｜高清：15fps · 最长边 ≤1280px"), in: recCard,
            onSelect: bindIndexedConfig { cfg, idx in
                let presets: [(Int, Int)] = [(10, 720), (12, 960), (15, 1280)]
                guard presets.indices.contains(idx) else { return false }
                cfg.recordingOptions.gifFPS = presets[idx].0
                cfg.recordingOptions.gifMaxLongSide = presets[idx].1
                return true
            }
        )
        modeControls.mp4ResSegment = addSegmentRow(
            L("MP4 清晰度"), row: 1, width: 276, items: MP4ResolutionPreset.allCases.map(\.title), selectedIndex: 1,
            tip: L("标准：最长边 ≤1280px（适合聊天秒发）｜高清：最长边 ≤1920px（默认推荐）｜原画：Retina 1:1 原生像素"), in: recCard,
            onSelect: bindIndexedConfig { cfg, idx in
                let list = MP4ResolutionPreset.allCases
                guard list.indices.contains(idx) else { return false }
                cfg.recordingOptions.mp4Resolution = list[idx]; return true
            }
        )
        let maxScreenHz = NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60
        let nativeBadge = min(120, max(60, maxScreenHz))
        modeControls.mp4FpsSegment = addSegmentRow(
            L("MP4 录制帧率"), row: 2, width: 276, items: ["30 fps", "60 fps", L("原刷(%@)", nativeBadge)], mono: true,
            tip: L("「原刷」自动读取当前显示器刷新率（当前屏最高 %@fps；原画超 2560px 时自动稳帧 60fps 防硬件掉帧），码率随帧率自适应拉升", nativeBadge), in: recCard,
            onSelect: bindIndexedConfig { cfg, idx in
                let modes = MP4FrameRateMode.allCases
                guard modes.indices.contains(idx) else { return false }
                let picked = modes[idx]
                cfg.recordingOptions.mp4FPSMode = picked
                cfg.recordingOptions.mp4FPS = (picked == .fps30) ? 30 : (picked == .fps60 ? 60 : nativeBadge)
                return true
            }
        )
        modeControls.recordCursorSwitch = addBoolSwitchRow(L("录屏显示鼠标光标"), row: 3, isOn: true, in: recCard, \.recordingOptions.showsCursor)
        modeControls.recordAudioSwitch = addSwitchRow(
            L("MP4 录制系统音频"), row: 4,
            tip: L("仅对 MP4 生效（ScreenCaptureKit 原生内录系统声音，自动排除 MSnip 自身提示音）"), in: recCard,
            onToggle: bindBoolConfig(\.recordingOptions.captureSystemAudio) { $0.syncDualAudioModeControlAlpha() }
        )
        modeControls.recordMicSwitch = addSwitchRow(
            L("MP4 录制麦克风旁白"), row: 5,
            tip: L("仅对 MP4 生效（开启时按需申请系统麦克风权限，可与系统内录同时录制，录完自动释放设备）"), in: recCard
        ) { [weak self] on in
            guard let self else { return }
            if !on {
                self.onAppConfigMutated? { $0.recordingOptions.captureMicrophone = false }
                self.syncDualAudioModeControlAlpha()
                return
            }
            if MicrophoneCapture.isAuthorized {
                self.onAppConfigMutated? { $0.recordingOptions.captureMicrophone = true }
                self.syncDualAudioModeControlAlpha()
                return
            }
            // 系统 TCC 弹窗抢焦点及点击「允许」期间暂停自动关窗，并提前捕获持久化回调，
            // 防止点完系统授权框后设置窗已销毁导致开关状态未落盘、用户被迫再点第二次
            let mutateConfig = self.onAppConfigMutated
            Task { @MainActor [weak self] in
                let granted: Bool
                if let self {
                    granted = await self.withAutoCloseSuppressed {
                        await MicrophoneCapture.requestPermissionIfNeeded()
                    }
                } else {
                    granted = await MicrophoneCapture.requestPermissionIfNeeded()
                }
                if granted {
                    mutateConfig? { $0.recordingOptions.captureMicrophone = true }
                    self?.modeControls.recordMicSwitch?.isOn = true
                    self?.syncDualAudioModeControlAlpha()
                } else {
                    self?.modeControls.recordMicSwitch?.isOn = false
                    self?.syncDualAudioModeControlAlpha()
                    ToastHUD.show(
                        message: L("未获得麦克风权限"),
                        subtitle: L("请在「系统设置 › 隐私与安全性 › 麦克风」中允许 MSnip"),
                        actionTitle: L("打开设置 ›"),
                        essential: true,
                        onAction: { [weak self] in
                            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                                self?.autoClose.keepOpenForExternalAction()
                                NSWorkspace.shared.open(u)
                            }
                        }
                    )
                }
            }
        }
        let dualTip = L("仅同时开启系统音频与麦克风时生效。混音单轨（推荐）：录完自动将两路合为一条立体声轨，微信、IINA 与网页播放器均可同时听见双路声音（建议佩戴耳机避免外放回声）；独立双轨：保留原分轨便于剪映、Final Cut Pro 等后期分别调音")
        let (dualRow, dualSeg) = addDynSegmentRow(
            L("MP4 双路音频"), cardW: cardW, items: MP4AudioTrackMode.allCases.map(\.title), tip: dualTip, in: recCard,
            onSelect: bindIndexedConfig { cfg, idx in
                let modes = MP4AudioTrackMode.allCases
                guard modes.indices.contains(idx) else { return false }
                cfg.recordingOptions.mp4AudioTrackMode = modes[idx]; return true
            }
        )
        dualRow.frame.origin.y = rowH * 6
        modeControls.mp4AudioModeRow = dualRow; modeControls.mp4AudioModeSegment = dualSeg

        // 2) 命名、贴图与反馈（装入容器随「MP4 双路音频」展开/收起平滑联动）
        let below = GeekFlippedView(frame: NSRect(x: 0, y: recCard.frame.maxY + sectionGap, width: content.bounds.width, height: 10))
        below.autoresizingMask = [.width]; content.addSubview(below); modeControls.belowRecContainer = below
        let extCard = makeSettingsCard(title: L("命名、贴图与反馈"), rows: 8, y: 0, cardX: cardX, cardW: cardW, in: below)

        let rightColW: CGFloat = 276
        let rightColX = cardW - insetX - rightColW

        let fnTip = L("支持占位符：{date} {time} {yyyy} {MM} {dd} {HH} {mm} {ss} {w} {h}（留空自动恢复默认）")
        addRowLabel(L("保存文件名模板"), y: 0, height: rowH, in: extCard, toolTip: fnTip)
        let fnPreview = NSTextField.msnipLabel(size: 11.5, color: GeekTheme.inkMuted, align: .right, mono: true, truncate: .byTruncatingMiddle)
        GeekTheme.placeCentered(fnPreview, x: 146, width: max(40, rightColX - 158), centerY: rowH * 0.5)
        fnPreview.autoresizingMask = [.width]
        extCard.addSubview(fnPreview)
        modeControls.extra.filenamePreviewLabel = fnPreview

        let fnField = NSTextField()
        let fnBox = GeekInputBox(frame: NSRect(x: rightColX, y: segY, width: rightColW, height: segH), field: fnField, placeholder: SaveFilenameTemplate.defaultTemplate, mono: true)
        fnBox.autoresizingMask = [.minXMargin]
        fnBox.hintToolTip = fnTip
        bindInlineField(
            fnField,
            onChange: { [weak self] _ in self?.updateFilenamePreview() },
            onCommit: { [weak self] raw in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let val = trimmed.isEmpty ? SaveFilenameTemplate.defaultTemplate : trimmed
                self?.modeControls.extra.filenameField?.stringValue = val
                self?.updateFilenamePreview()
                self?.onAppConfigMutated? { $0.filenameTemplate = val }
            }
        )
        modeControls.extra.filenameField = fnField
        extCard.addSubview(fnBox)

        extCard.addHairline(atY: rowH)
        let glowTip = L("拖动进度条精细调节贴图默认发光边（0% 为关闭，双击滑条复位 45%），与贴图 ⌥+滚轮实时双向同步")
        addRowLabel(L("贴图默认发光边"), y: rowH, height: rowH, in: extCard, toolTip: glowTip)
        let glowSlider = GeekProgressSlider(value: 0.45, defaultValue: 0.45, zeroLabel: L("关闭"))
        glowSlider.toolTip = glowTip
        glowSlider.frame = NSRect(x: rightColX, y: rowH + segY, width: rightColW, height: segH)
        glowSlider.autoresizingMask = [.minXMargin]
        glowSlider.onChange = { [weak self] v in self?.onPreviewPinGlow?(v) }
        glowSlider.onCommit = { [weak self] v in self?.onAppConfigMutated? { $0.pinGlowStrength = v } }
        modeControls.extra.pinGlowSlider = glowSlider
        extCard.addSubview(glowSlider)

        modeControls.extra.autoAddScreenshotsToShelfSwitch = addBoolSwitchRow(
            L("截图自动加入暂存架"), row: 2, isOn: true,
            tip: L("关闭后，可在截图工具栏点「暂存」，或在最近截图的「更多」中手动加入。录屏和最近截图不受影响。"),
            in: extCard, \.autoAddScreenshotsToShelf
        )

        modeControls.extra.shelfTriggerSeg = addSegmentRow(
            L("顶部暂存架显示方式"), row: 3, width: rightColW, items: TopShelfTriggerMode.allCases.map(\.title),
            tip: L("悬停展开：鼠标在屏幕顶边停留 0.55 秒，或将文件拖到顶边。也可用快捷键切换，或让暂存架常驻顶部。"), in: extCard,
            onSelect: bindIndexedConfig({ cfg, idx in
                let all = TopShelfTriggerMode.allCases
                guard all.indices.contains(idx) else { return false }
                cfg.topShelfTriggerMode = all[idx]; cfg.topShelfHoverEnabled = (all[idx] != .manualOnly); return true
            }, after: { w in
                let hover = (w.appConfigProvider?().topShelfTriggerMode ?? .topEdgeHover) == .topEdgeHover
                w.modeControls.extra.shelfTriggerZoneSeg?.alphaValue = hover ? 1.0 : 0.55
            })
        )

        modeControls.extra.shelfTriggerZoneSeg = addSegmentRow(
            L("顶部暂存架悬停热区"), row: 4, width: rightColW, items: TopShelfTriggerZone.allCases.map(\.title),
            tip: L("自动避让（推荐）：检测到灵动岛类 App 时自动改为顶边左右双翼触发，互不遮挡；顶边中央：仅顶边正中触发；避开灵动岛：始终在刘海/顶边两侧触发"), in: extCard,
            onSelect: bindIndexedConfig { cfg, idx in
                let all = TopShelfTriggerZone.allCases
                guard all.indices.contains(idx) else { return false }
                cfg.topShelfTriggerZone = all[idx]; return true
            }
        )

        modeControls.extra.quickAccessModeSeg = addSegmentRow(
            L("右下角预览速览卡"), row: 5, width: rightColW, items: QuickAccessDisplayMode.allCases.map(\.title), selectedIndex: 1,
            tip: L("关闭：不弹预览卡；保存与录屏（推荐）：保存文件、录屏完成或一键全屏/重截后在屏幕右下角显示 3.5 秒速览卡，普通框选复制静默无打扰；全部截图：连普通框选与长图复制也弹出速览卡"), in: extCard,
            onSelect: bindIndexedConfig { cfg, idx in
                let all = QuickAccessDisplayMode.allCases
                guard all.indices.contains(idx) else { return false }
                cfg.quickAccessMode = all[idx]; cfg.showQuickAccessOverlay = (all[idx] != .off); return true
            }
        )

        // 一体化步进输入框（− | 数值 单位 | +），两行同宽且右边与全卡控件列严格对齐
        let stepperW: CGFloat = MSnipL10n.usesEnglish ? 156 : 138

        let histTip = L("最近截图保留 0–200 张。设为 0 清空并关闭历史记录，手动暂存的图片仍会保留。")
        modeControls.extra.historyLimitStepper = addGeneralNumericStepperRow(
            L("保留历史截图数量"), row: 6, width: stepperW, unit: L("张"), tip: histTip,
            inputHint: L("输入 0–200，回车或失焦保存"), minusLabel: L("减少历史截图数量"), plusLabel: L("增加历史截图数量"), in: extCard,
            onStep: { [weak self] delta in self?.stepHistoryLimit(delta) },
            onCommitRaw: { [weak self] raw in
                let fb = self?.appConfigProvider?().captureHistoryLimit ?? CaptureHistoryLimitPolicy.defaultLimit
                self?.applyHistoryLimit(CaptureHistoryLimitPolicy.parse(raw, fallback: fb))
            }
        )

        let toastTip = L("底部轻提示停留秒数（0–30），设为 0 仅静音日常提示，错误与权限提醒仍保留")
        modeControls.extra.toastDurationStepper = addGeneralNumericStepperRow(
            L("通知停留时间"), row: 7, width: stepperW, unit: L("秒"), tip: toastTip,
            inputHint: L("输入 0–30（支持小数如 1.5），回车或失焦保存"), minusLabel: L("减少通知停留时间"), plusLabel: L("增加通知停留时间"), in: extCard,
            onStep: { [weak self] delta in self?.stepToastDuration(delta) },
            onCommitRaw: { [weak self] raw in
                let fb = self?.appConfigProvider?().toastDurationSeconds ?? ToastDurationPolicy.defaultSeconds
                self?.applyToastDuration(ToastDurationPolicy.parse(raw, fallback: fb))
            }
        )

        // 3) 配置与诊断（2 行，4 枚按钮等宽排成严格 2×2 网格）
        let y2 = extCard.frame.maxY + sectionGap
        let bakCard = makeSettingsCard(title: L("配置与诊断"), rows: 2, y: y2, cardX: cardX, cardW: cardW, in: below)

        let exportBtn = GeekButton(title: L("导出配置"), style: .subtle)
        let importBtn = GeekButton(title: L("导入配置"), style: .subtle)
        let logBtn = GeekButton(title: L("打开日志"), style: .subtle)
        let diagBtn = GeekButton(title: L("复制诊断信息"), style: .subtle)
        let actionBtnW = [exportBtn, importBtn, logBtn, diagBtn].map { $0.widthFitting(atLeast: 102) }.max() ?? 102
        let rightBtnX = cardW - insetX - actionBtnW
        let leftBtnX = rightBtnX - 8 - actionBtnW

        let bakTip = L("导入/导出常规偏好、保存格式与快捷键配置（自动排除全部 API Key 保证密钥安全）")
        addRowLabel(L("备份与迁移配置"), y: 0, height: rowH, in: bakCard, toolTip: bakTip)
        @inline(never) func placeBakBtn(_ btn: GeekButton, x: CGFloat, y: CGFloat, tip: String? = nil, onClick: @escaping () -> Void) {
            btn.frame = NSRect(x: x, y: y, width: actionBtnW, height: segH)
            btn.autoresizingMask = [.minXMargin]
            if let tip { btn.toolTip = tip }
            btn.onClick = onClick
            bakCard.addSubview(btn)
        }
        placeBakBtn(exportBtn, x: leftBtnX, y: segY) { [weak self] in
            guard let self else { return }
            let cfg = self.appConfigProvider?() ?? AppConfig()
            self.withAutoCloseSuppressed { AppConfigPortability.exportConfigInteractive(cfg) }
        }
        placeBakBtn(importBtn, x: rightBtnX, y: segY) { [weak self] in
            guard let self else { return }
            let imported = self.withAutoCloseSuppressed { AppConfigPortability.importConfigInteractive() }
            guard let imported else { return }
            self.onAppConfigMutated? { $0 = imported }
            self.applyAppearanceMode(imported.appearanceMode, persist: false)
            self.applySurfaceStyle(imported.surfaceStyle, persist: false)
            self.refreshGeneralPageUI()
        }

        bakCard.addHairline(atY: rowH)
        let diagTip = L("复制系统版本、芯片架构、屏幕拓扑、权限状态、近期崩溃报告与最近运行日志到剪贴板，便于反馈问题（不含密钥、截图或识别内容；日志只存于本机 ~/Library/Logs/MSnip）")
        addRowLabel(L("诊断信息与日志"), y: rowH, height: rowH, in: bakCard, toolTip: diagTip)
        placeBakBtn(logBtn, x: leftBtnX, y: rowH + segY, tip: L("在访达中显示本地运行日志 msnip.log")) { DiagnosticLogging.revealLogFile() }
        placeBakBtn(diagBtn, x: rightBtnX, y: rowH + segY) { [weak self] in
            ClipboardAndSave.copyText(AppConfigPortability.buildDiagnosticReport(config: self?.appConfigProvider?() ?? AppConfig()))
            ToastHUD.show(message: L("✓ 已复制诊断信息（含最近日志）到剪贴板"))
        }

        below.frame.size.height = bakCard.frame.maxY
        syncDualAudioModeControlAlpha()
        return below.frame.maxY
    }

    private func syncDualAudioModeControlAlpha() {
        let dualOn = (modeControls.recordAudioSwitch?.isOn ?? false) && (modeControls.recordMicSwitch?.isOn ?? false)
        guard let recCard = modeControls.recCard, let row = modeControls.mp4AudioModeRow,
              let below = modeControls.belowRecContainer, let content = recCard.superview else { return }
        row.isHidden = !dualOn
        let newH: CGFloat = 44 * (dualOn ? 7 : 6)
        guard abs(recCard.frame.height - newH) > 0.5 else { return }
        recCard.frame.size.height = newH; recCard.needsDisplay = true
        below.frame.origin.y = recCard.frame.maxY + 20
        content.frame.size.height = below.frame.maxY + 24
    }

    private func updateFilenamePreview() {
        guard let template = modeControls.extra.filenameField?.stringValue else { return }
        let ext = (appConfigProvider?().exportImageFormat.resolvedForCurrentOS ?? .png).fileExtension
        let sample = SaveFilenameTemplate.render(template: template, pixelWidth: 1920, pixelHeight: 1080, fileExtension: ext)
        modeControls.extra.filenamePreviewLabel?.stringValue = L("例：%@", sample)
        modeControls.extra.filenamePreviewLabel?.toolTip = L("示例导出文件名：%@", sample)
    }

    func refreshRecordingControlsUI(with cfg: AppConfig) {
        let ro = cfg.recordingOptions
        modeControls.gifPresetSegment?.selectedIndex = ro.gifMaxLongSide <= 760 ? 0 : (ro.gifMaxLongSide >= 1080 ? 2 : 1)
        if let rIdx = MP4ResolutionPreset.allCases.firstIndex(of: ro.mp4Resolution) { modeControls.mp4ResSegment?.selectedIndex = rIdx }
        if let fIdx = MP4FrameRateMode.allCases.firstIndex(of: ro.mp4FPSMode) { modeControls.mp4FpsSegment?.selectedIndex = fIdx }
        modeControls.recordCursorSwitch?.isOn = ro.showsCursor
        modeControls.recordAudioSwitch?.isOn = ro.captureSystemAudio
        modeControls.recordMicSwitch?.isOn = ro.captureMicrophone
        if let aIdx = MP4AudioTrackMode.allCases.firstIndex(of: ro.mp4AudioTrackMode) { modeControls.mp4AudioModeSegment?.selectedIndex = aIdx }
        syncDualAudioModeControlAlpha()
        modeControls.extra.filenameField?.stringValue = cfg.filenameTemplate
        updateFilenamePreview()
        modeControls.extra.pinGlowSlider?.value = cfg.pinGlowStrength
        if let sIdx = TopShelfTriggerMode.allCases.firstIndex(of: cfg.topShelfTriggerMode) { modeControls.extra.shelfTriggerSeg?.selectedIndex = sIdx }
        if let zIdx = TopShelfTriggerZone.allCases.firstIndex(of: cfg.topShelfTriggerZone) { modeControls.extra.shelfTriggerZoneSeg?.selectedIndex = zIdx }
        modeControls.extra.shelfTriggerZoneSeg?.alphaValue = (cfg.topShelfTriggerMode == .topEdgeHover) ? 1.0 : 0.55
        modeControls.extra.autoAddScreenshotsToShelfSwitch?.isOn = cfg.autoAddScreenshotsToShelf
        syncHistoryLimitControls(cfg.captureHistoryLimit)
        if let qIdx = QuickAccessDisplayMode.allCases.firstIndex(of: cfg.quickAccessMode) { modeControls.extra.quickAccessModeSeg?.selectedIndex = qIdx }
        syncToastDurationControls(cfg.toastDurationSeconds)
    }

    @inline(never) private func addGeneralNumericStepperRow(
        _ title: String,
        row: Int,
        width: CGFloat,
        unit: String,
        tip: String,
        inputHint: String,
        minusLabel: String,
        plusLabel: String,
        in card: GeekCardView,
        onStep: @escaping (Int) -> Void,
        onCommitRaw: @escaping (String) -> Void
    ) -> GeekNumericStepper {
        let insetX: CGFloat = 16, rowH: CGFloat = 44, ctrlH: CGFloat = 28, ctrlY: CGFloat = 8
        let y = rowH * CGFloat(row)
        if row > 0 { card.addHairline(atY: y) }
        addRowLabel(title, y: y, height: rowH, in: card, toolTip: tip)

        let frame = NSRect(x: card.bounds.width - insetX - width, y: y + ctrlY, width: width, height: ctrlH)
        let stepper = GeekNumericStepper(frame: frame, unit: unit, minusLabel: minusLabel, plusLabel: plusLabel)
        stepper.autoresizingMask = [.minXMargin]
        stepper.toolTip = tip
        stepper.field.toolTip = inputHint
        stepper.onStep = onStep
        bindInlineField(stepper.field, onStep: onStep, onCommit: onCommitRaw)
        card.addSubview(stepper)
        return stepper
    }

    private func stepHistoryLimit(_ delta: Int) {
        let fallback = appConfigProvider?().captureHistoryLimit ?? CaptureHistoryLimitPolicy.defaultLimit
        let base = modeControls.extra.historyLimitStepper.map { CaptureHistoryLimitPolicy.parse($0.field.stringValue, fallback: fallback) } ?? fallback
        applyHistoryLimit(CaptureHistoryLimitPolicy.stepped(from: base, delta: delta))
    }

    private func applyHistoryLimit(_ value: Int) {
        let clamped = CaptureHistoryLimitPolicy.clamped(value)
        syncHistoryLimitControls(clamped)
        let current = appConfigProvider?().captureHistoryLimit
        guard current != clamped else { return }
        onAppConfigMutated? { $0.captureHistoryLimit = clamped }
    }

    private func syncHistoryLimitControls(_ value: Int) {
        let clamped = CaptureHistoryLimitPolicy.clamped(value)
        modeControls.extra.historyLimitStepper?.field.stringValue = "\(clamped)"
        modeControls.extra.historyLimitStepper?.canDecrement = clamped > CaptureHistoryLimitPolicy.validRange.lowerBound
        modeControls.extra.historyLimitStepper?.canIncrement = clamped < CaptureHistoryLimitPolicy.validRange.upperBound
    }

    private func stepToastDuration(_ delta: Int) {
        let fallback = appConfigProvider?().toastDurationSeconds ?? ToastDurationPolicy.defaultSeconds
        let base = modeControls.extra.toastDurationStepper.map { ToastDurationPolicy.parse($0.field.stringValue, fallback: fallback) } ?? fallback
        applyToastDuration(ToastDurationPolicy.stepped(from: base, delta: delta))
    }

    private func applyToastDuration(_ value: Double) {
        let clamped = ToastDurationPolicy.clamped(value)
        syncToastDurationControls(clamped)
        let current = appConfigProvider?().toastDurationSeconds
        if let current, abs(current - clamped) < 0.01 { return }
        onAppConfigMutated? { $0.toastDurationSeconds = clamped }
    }

    private func syncToastDurationControls(_ value: Double) {
        let clamped = ToastDurationPolicy.clamped(value)
        modeControls.extra.toastDurationStepper?.field.stringValue = ToastDurationPolicy.formatInput(clamped)
        modeControls.extra.toastDurationStepper?.canDecrement = clamped > ToastDurationPolicy.validRange.lowerBound + 0.01
        modeControls.extra.toastDurationStepper?.canIncrement = clamped < ToastDurationPolicy.validRange.upperBound - 0.01
    }
}

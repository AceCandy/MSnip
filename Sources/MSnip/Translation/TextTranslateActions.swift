import AppKit
import Foundation
import MSnipCore

/// 独立纯文本翻译浮窗的翻译执行、多引擎并行调度、词典/朗读联动、历史回看与复制/回填动作扩展
@MainActor
extension TextTranslateWindowController {
    func syncControlsFromState() {
        modeBar.selectedMode = selectedMode
        sourceLangPill.customDisplayTitle = selectedSourceLang.shortDisplayName
        targetLangPill.customDisplayTitle = selectedTargetLang.shortDisplayName
        mergeLinesBtn.isToggledOn = autoMergeLines

        let enabled = TranslationService.shared.selectableProfiles
        enginePill.items = enabled.map(\.displayName)
        enginePill.itemSubtitles = enabled.map { Self.serviceKindBadge($0.kind) }
        let parallel = activeCompareProfiles
        compareBtn.isToggledOn = parallel.count >= 2
        if parallel.count >= 2 {
            enginePill.customDisplayTitle = L("并行 · %@ 引擎", parallel.count)
        } else {
            enginePill.customDisplayTitle = nil
            if let id = currentSingleEngineID, let idx = enabled.firstIndex(where: { $0.id == id }) {
                enginePill.selectedIndex = idx
            } else {
                enginePill.selectedIndex = 0
            }
        }
        syncPinButton()
    }

    func syncPinButton() {
        pinBtn.isToggledOn = isPinned
        pinBtn.symbolName = isPinned ? "pin.fill" : "pin"
        pinBtn.toolTip = isPinned
            ? L("当前已固定置顶（点击取消固定，失焦后自动收起）")
            : L("固定在屏幕上（当前失焦自动收起，点击钉住保持显示）")
    }

    func togglePin() {
        isPinned.toggle()
        ResultWindowKind.textTranslate.isAlwaysOnTop = isPinned
        if isPinned, let f = window?.frame {
            ResultWindowKind.textTranslate.saveFixedFrame(f)
        }
        syncPinButton()
    }

    func selectMode(_ mode: TranslationTaskMode) {
        selectedMode = mode
        modeBar.selectedMode = mode
        if mode != .translate {
            dictionaryTask?.cancel()
            currentDictEntry = nil
            dictionaryCard.isHidden = true
        }
        if !isParallelMode, let first = resultCards.first {
            first.titleLabel.stringValue = mode.title
            first.layoutCard()
        }
        relayoutContent(autoAdjustHeight: true)
        triggerTranslationIfNonEmpty()
    }

    static func serviceKindBadge(_ kind: TranslationProviderKind) -> String {
        switch kind {
        case .appleNative:
            return L("免费离线")
        case .googleFree:
            return L("免 Key")
        case .openAICompatible, .openAIResponses, .anthropicCompatible, .geminiNative:
            return "LLM"
        case .customWebhook:
            return "Webhook"
        case .microsoft, .tencent, .baidu, .youdao, .caiyun, .niutrans, .deepl:
            return L("云翻译")
        }
    }

    func flushPendingAutoHeightIfNeeded() {
        guard pendingAutoHeightAfterPopover else { return }
        pendingAutoHeightAfterPopover = false
        relayoutContent(autoAdjustHeight: true)
    }

    func showCompareProfilesMenu(anchoredTo anchor: NSView) {
        let cap = CompareEngineSelection.maxParallelCount
        MSnipOptionPopover.shared.showMultiSelect(
            anchoredTo: anchor,
            dark: ResultWindowChrome.prefersDarkAppearance,
            headerTitle: L("多引擎并行对照"),
            headerSubtitle: L("勾选 2–%@ 个服务同时对比", cap),
            maxSelection: cap,
            itemsProvider: { [weak self] in
                guard let self else { return [] }
                let selectedIDs = self.effectiveCompareSelectionIDs
                let atCap = selectedIDs.count >= cap
                return TranslationService.shared.selectableProfiles.map { profile in
                    let checked = selectedIDs.contains(profile.id)
                    return MSnipOptionItem(
                        id: profile.id.uuidString,
                        title: profile.displayName,
                        subtitle: Self.serviceKindBadge(profile.kind),
                        isSelected: checked,
                        isEnabled: checked || !atCap
                    )
                }
            },
            footerProvider: { [weak self] in
                guard let self else { return nil }
                if self.activeCompareProfiles.count >= 2 {
                    return MSnipOptionFooterAction(
                        title: L("切回单引擎模式"),
                        symbol: "arrow.uturn.backward",
                        isEnabled: true
                    ) { [weak self] in
                        self?.resetSingleEngineMode()
                    }
                }
                return MSnipOptionFooterAction(
                    title: L("再勾选 1 个服务开启并行对比"),
                    symbol: "info.circle",
                    isEnabled: false
                )
            },
            minWidth: 256,
            maxWidth: 330,
            onDidClose: { [weak self] in
                self?.flushPendingAutoHeightIfNeeded()
            }
        ) { [weak self] idx, _ in
            self?.toggleCompareProfile(at: idx)
        }
    }

    private func toggleCompareProfile(at index: Int) {
        let enabled = TranslationService.shared.selectableProfiles
        guard enabled.indices.contains(index) else { return }
        let pid = enabled[index].id
        let next = CompareEngineSelection.toggle(
            profileID: pid,
            compareIDs: compareProfileIDs,
            activeSingleID: currentSingleEngineID,
            availableIDs: enabled.map(\.id)
        )
        guard next.activeSingleID != selectedEngineID || next.compareIDs != compareProfileIDs else { return }
        selectedEngineID = next.activeSingleID
        compareProfileIDs = next.compareIDs
        TranslationService.shared.updateSettings {
            $0.activeProfileID = next.activeSingleID
            $0.compareProfileIDs = next.compareIDs
        }
        rebuildResultCards()
        syncControlsFromState()
        relayoutContent(autoAdjustHeight: true)
        triggerTranslationIfNonEmpty()
    }

    private func resetSingleEngineMode() {
        let fallbackSingle = activeCompareProfiles.first?.id ?? currentSingleEngineID
        selectedEngineID = fallbackSingle
        compareProfileIDs = []
        TranslationService.shared.updateSettings {
            $0.activeProfileID = fallbackSingle
            $0.compareProfileIDs = []
        }
        rebuildResultCards()
        syncControlsFromState()
        relayoutContent(autoAdjustHeight: true)
        triggerTranslationIfNonEmpty()
    }

    func toggleMergeLineBreaks() {
        autoMergeLines.toggle()
        mergeLinesBtn.isToggledOn = autoMergeLines
        TranslationService.shared.updateSettings { $0.autoMergeLineBreaks = autoMergeLines }

        let current = sourceTextView.string
        guard !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if autoMergeLines {
            if rawSourceBeforeMerge == nil { rawSourceBeforeMerge = current }
            setSourceTextProgrammatically(TextTranslationPipeline.mergeLineBreaks(current))
        } else if let original = rawSourceBeforeMerge {
            setSourceTextProgrammatically(original)
        }
        updateSourceMetaAndPlaceholder(autoResize: true)
        triggerTranslation()
    }

    func applySplitCodeIdentifiers() {
        let current = sourceTextView.string
        guard !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let split = TextTranslationPipeline.splitCodeIdentifiers(current)
        guard split != current else { return }
        rawSourceBeforeMerge = nil
        setSourceTextProgrammatically(split)
        updateSourceMetaAndPlaceholder(autoResize: true)
        triggerTranslation()
    }

    func swapLanguages() {
        let sample = sourceTextView.string
        guard let swapped = TranslationLanguageSwap.swap(source: selectedSourceLang, target: selectedTargetLang, sampleText: sample) else {
            showTemporaryHint(L("自定义目标风格不支持直接互换"))
            return
        }
        selectedSourceLang = swapped.source
        selectedTargetLang = swapped.target
        sourceLangPill.customDisplayTitle = swapped.source.shortDisplayName
        targetLangPill.customDisplayTitle = swapped.target.shortDisplayName
        // 互换只作用于这个窗口：写进全局会把截图翻译的「自动互译」换成固定方向
        if let activeText = activeResultText(), activeResultSucceeded() {
            rawSourceBeforeMerge = nil
            setSourceTextProgrammatically(activeText)
            updateSourceMetaAndPlaceholder(autoResize: true)
        }
        triggerTranslationIfNonEmpty()
    }

    func clearInput() {
        translationTask?.cancel()
        dictionaryTask?.cancel()
        streamingRelayoutWork?.cancel(); streamingRelayoutWork = nil
        speechPronouncer.stop()
        translationToken &+= 1
        rawSourceBeforeMerge = nil
        currentDictEntry = nil
        dictionaryCard.isHidden = true
        setSourceTextProgrammatically("")
        resetResultCardsText(placeholder: "")
        updateSourceMetaAndPlaceholder(autoResize: true)
        window?.makeFirstResponder(sourceTextView)
    }

    func triggerTranslationIfNonEmpty() {
        guard !sourceTextView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        triggerTranslation()
    }

    func triggerTranslation() {
        let source = sourceTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else {
            window?.makeFirstResponder(sourceTextView)
            return
        }
        translationTask?.cancel()
        dictionaryTask?.cancel()
        streamingRelayoutWork?.cancel(); streamingRelayoutWork = nil
        speechPronouncer.stop()
        translationToken &+= 1
        let token = translationToken

        // 1) 单词 / 短语毫秒查系统内建词典（仅翻译模式且开启系统词典设置）
        refreshDictionaryIfEligible(for: source, token: token)

        // 2) 单引擎或 2–3 引擎并行流式请求
        let parallelProfiles = activeCompareProfiles
        if parallelProfiles.count >= 2 {
            runParallelTranslation(source: source, profiles: parallelProfiles, token: token)
        } else {
            runSingleTranslation(source: source, token: token)
        }
    }

    /// 合并多路流式输出引起的全窗重排（65ms 节流合并，单引擎/6 引擎并发流式不反复触发全量 CoreText 测高与 setFrame）
    func scheduleStreamingRelayout() {
        guard streamingRelayoutWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.streamingRelayoutWork = nil
                self.relayoutContent(autoAdjustHeight: true)
            }
        }
        streamingRelayoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.065, execute: work)
    }

    func flushStreamingRelayoutNow() {
        streamingRelayoutWork?.cancel()
        streamingRelayoutWork = nil
        relayoutContent(autoAdjustHeight: true)
    }

    private func runSingleTranslation(source: String, token: UInt64) {
        if resultCards.count != 1 { rebuildResultCards() }
        guard let card = resultCards.first else { return }
        card.titleLabel.stringValue = selectedMode.title
        card.textView.string = L("正在翻译…")
        card.badgeLabel.stringValue = L("正在请求翻译…")
        card.hasFinishedResult = false
        card.badgeLabel.textColor = MSnipUITheme.accent
        card.layoutCard()
        flushStreamingRelayoutNow()

        let srcLang = selectedSourceLang, dstLang = selectedTargetLang
        let mode = selectedMode, engID = selectedEngineID, hostWin = self.window
        var lastGrowthLen = 0

        translationTask = Task { @MainActor [weak self, weak card] in
            guard let self, let card else { return }
            do {
                let res = try await TranslationService.shared.translateDocument(
                    text: source, sourceOverride: srcLang, targetOverride: dstLang,
                    mode: mode, profileOverrideID: engID, hostWindow: hostWin,
                    onStreamChunk: { [weak self, weak card] partial in
                        guard let self, let card, self.translationToken == token else { return }
                        card.textView.string = partial
                        if partial.count - lastGrowthLen >= 48 {
                            lastGrowthLen = partial.count
                            self.scheduleStreamingRelayout()
                        }
                    }
                )
                guard !Task.isCancelled, self.translationToken == token else { return }
                card.textView.string = res.translatedText
                let fbNote = res.usedFallback ? L(" (备选)") : ""
                let skipNote = res.skippedDefault.map { " · \($0.shortReasonText)" } ?? ""
                card.badgeLabel.stringValue = "✓ \(res.providerName)\(fbNote) · \(res.elapsedMs)ms\(skipNote)"
                card.hasFinishedResult = true
                card.badgeLabel.textColor = MSnipUITheme.success
                self.flushStreamingRelayoutNow()
                self.onRecordHistory?(TextTranslationHistoryItem(
                    sourceText: source, translatedText: res.translatedText,
                    sourceLang: srcLang, targetLang: dstLang, mode: mode,
                    providerName: res.providerName, profileID: res.profileID
                ))
            } catch {
                guard !Task.isCancelled, self.translationToken == token else { return }
                card.textView.string = L("翻译未完成：%@\n\n点击右上角设置图标可切换免费的 macOS 原生离线翻译或检查 API Key。", error.localizedDescription)
                card.badgeLabel.stringValue = L("翻译未完成")
                card.hasFinishedResult = false
                card.badgeLabel.textColor = MSnipUITheme.warning
                self.flushStreamingRelayoutNow()
            }
        }
    }

    private func runParallelTranslation(source: String, profiles: [TranslationProviderProfile], token: UInt64) {
        if resultCards.count != profiles.count { rebuildResultCards() }
        for card in resultCards {
            card.textView.string = L("正在翻译…")
            card.badgeLabel.stringValue = L("请求中…")
            card.hasFinishedResult = false
            card.badgeLabel.textColor = MSnipUITheme.accent
            card.layoutCard()
        }
        flushStreamingRelayoutNow()

        let srcLang = selectedSourceLang, dstLang = selectedTargetLang
        let mode = selectedMode, hostWin = self.window
        let cardsSnapshot = resultCards

        translationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await withTaskGroup(of: (UUID, String, String)?.self) { group in
                for (idx, profile) in profiles.enumerated() {
                    guard cardsSnapshot.indices.contains(idx) else { continue }
                    let card = cardsSnapshot[idx]
                    group.addTask { @MainActor [weak self, weak card] in
                        guard let self, let card else { return nil }
                        var lastGrowthLen = 0
                        do {
                            let res = try await TranslationService.shared.translateExplicitProfile(
                                text: source, sourceOverride: srcLang, targetOverride: dstLang,
                                mode: mode, profile: profile, hostWindow: hostWin,
                                onStreamChunk: { [weak self, weak card] partial in
                                    guard let self, let card, self.translationToken == token else { return }
                                    card.textView.string = partial
                                    if partial.count - lastGrowthLen >= 40 {
                                        lastGrowthLen = partial.count
                                        self.scheduleStreamingRelayout()
                                    }
                                }
                            )
                            guard !Task.isCancelled, self.translationToken == token else { return nil }
                            card.textView.string = res.translatedText
                            card.badgeLabel.stringValue = "✓ \(res.elapsedMs)ms"
                            card.hasFinishedResult = true
                            card.badgeLabel.textColor = MSnipUITheme.success
                            self.flushStreamingRelayoutNow()
                            return (profile.id, res.translatedText, res.providerName)
                        } catch {
                            guard !Task.isCancelled, self.translationToken == token else { return nil }
                            card.textView.string = error.localizedDescription
                            card.badgeLabel.stringValue = L("翻译未完成")
                            card.hasFinishedResult = false
                            card.badgeLabel.textColor = MSnipUITheme.warning
                            self.flushStreamingRelayoutNow()
                            return nil
                        }
                    }
                }
                for await outcome in group {
                    guard !Task.isCancelled, self.translationToken == token else { break }
                    if let (pid, translated, providerName) = outcome {
                        self.onRecordHistory?(TextTranslationHistoryItem(
                            sourceText: source, translatedText: translated,
                            sourceLang: srcLang, targetLang: dstLang, mode: mode,
                            providerName: providerName, profileID: pid
                        ))
                    }
                }
            }
        }
    }

    func retranslateSingleCard(_ card: TranslationResultCardView) {
        guard let pid = card.profileID,
              let profile = TranslationService.shared.selectableProfiles.first(where: { $0.id == pid }) else {
            triggerTranslation()
            return
        }
        let source = sourceTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return }
        let token = translationToken
        let srcLang = selectedSourceLang, dstLang = selectedTargetLang
        let mode = selectedMode, hostWin = self.window
        card.isCollapsed = false
        card.textView.string = L("正在翻译…")
        card.badgeLabel.stringValue = L("请求中…")
        card.hasFinishedResult = false
        card.badgeLabel.textColor = MSnipUITheme.accent
        card.layoutCard()
        relayoutContent(autoAdjustHeight: true)
        Task { @MainActor [weak self, weak card] in
            guard let self, let card else { return }
            var lastGrowthLen = 0
            do {
                let res = try await TranslationService.shared.translateExplicitProfile(
                    text: source, sourceOverride: srcLang, targetOverride: dstLang,
                    mode: mode, profile: profile, hostWindow: hostWin,
                    onStreamChunk: { [weak self, weak card] partial in
                        guard let self, let card, self.translationToken == token else { return }
                        card.textView.string = partial
                        if partial.count - lastGrowthLen >= 40 {
                            lastGrowthLen = partial.count
                            self.scheduleStreamingRelayout()
                        }
                    }
                )
                guard self.translationToken == token else { return }
                card.textView.string = res.translatedText
                card.badgeLabel.stringValue = "✓ \(res.elapsedMs)ms"
                card.hasFinishedResult = true
                card.badgeLabel.textColor = MSnipUITheme.success
                self.flushStreamingRelayoutNow()
                self.onRecordHistory?(TextTranslationHistoryItem(
                    sourceText: source, translatedText: res.translatedText,
                    sourceLang: srcLang, targetLang: dstLang, mode: mode,
                    providerName: res.providerName, profileID: profile.id
                ))
            } catch {
                guard self.translationToken == token else { return }
                card.textView.string = error.localizedDescription
                card.badgeLabel.stringValue = L("翻译未完成")
                card.hasFinishedResult = false
                card.badgeLabel.textColor = MSnipUITheme.warning
                self.flushStreamingRelayoutNow()
            }
        }
    }

    func copyTextWithFeedback(_ text: String, closeAfterIfUnpinned: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { NSSound.beep(); return }
        ClipboardAndSave.copyText(trimmed)
        showTemporaryHint(L("✓ 已复制译文"))
        if closeAfterIfUnpinned && !isPinned { closeWindow() }
    }

    func copyActiveResult(closeAfterIfUnpinned: Bool) {
        guard let text = activeResultText() else { NSSound.beep(); return }
        copyTextWithFeedback(text, closeAfterIfUnpinned: closeAfterIfUnpinned)
    }

    func performPasteBack() {
        guard let text = activeResultText() else { NSSound.beep(); return }
        guard let target = sourceApp, !target.isTerminated else {
            copyTextWithFeedback(text)
            return
        }
        guard AXIsProcessTrusted() else {
            needsAccessibilityBanner = true
            relayoutContent(autoAdjustHeight: true)
            ToastHUD.show(message: L("请先授予「辅助功能」权限以支持一键回填"), actionTitle: L("前往授权 ›"), essential: true) { [weak self] in
                self?.onOpenAccessibilityGuide?()
            }
            return
        }
        let appToRestore = target
        if !isPinned { closeWindow() }
        _ = SelectionTextGrabber.pasteBack(text: text, to: appToRestore)
    }

    func showHistoryMenu() {
        let items = Array((historyItemsProvider?() ?? []).prefix(15))
        let opts = items.enumerated().map { idx, item in
            MSnipOptionItem(id: "\(idx)", title: item.previewLine, subtitle: item.translatedPreviewLine)
        }
        let footer: MSnipOptionFooterAction? = items.isEmpty ? nil : MSnipOptionFooterAction(
            title: L("清空翻译历史"),
            symbol: "trash",
            isDestructive: true
        ) { [weak self] in
            self?.onClearHistory?()
        }
        MSnipOptionPopover.shared.showSingleSelect(
            anchoredTo: historyBtn,
            dark: ResultWindowChrome.prefersDarkAppearance,
            headerTitle: L("翻译历史"),
            items: opts,
            emptyMessage: L("暂无翻译记录"),
            footer: footer,
            minWidth: 280,
            maxWidth: 360,
            onDidClose: { [weak self] in
                self?.flushPendingAutoHeightIfNeeded()
            }
        ) { [weak self] idx, _ in
            self?.applyHistoryItem(at: idx)
        }
    }

    private func refreshDictionaryIfEligible(for source: String, token: UInt64) {
        let allowDict = showDictionaryProvider?() ?? true
        if allowDict && selectedMode == .translate && TextTranslationPipeline.isLikelyDictionaryQuery(source) {
            dictionaryTask = Task { @MainActor [weak self] in
                let entry = await SystemDictionaryLookup.lookupOffMain(source)
                guard let self, !Task.isCancelled, self.translationToken == token else { return }
                self.currentDictEntry = entry
                if let entry {
                    self.dictionaryCard.configure(entry: entry)
                    self.dictionaryCard.isHidden = false
                } else {
                    self.dictionaryCard.isHidden = true
                }
                self.relayoutContent(autoAdjustHeight: true)
            }
        } else {
            currentDictEntry = nil
            dictionaryCard.isHidden = true
        }
    }

    private func applyHistoryItem(at index: Int) {
        let items = historyItemsProvider?() ?? []
        guard items.indices.contains(index) else { return }
        let entry = items[index]

        translationTask?.cancel()
        dictionaryTask?.cancel()
        streamingRelayoutWork?.cancel(); streamingRelayoutWork = nil
        speechPronouncer.stop()
        translationToken &+= 1
        let token = translationToken

        selectedMode = entry.mode
        modeBar.selectedMode = entry.mode
        selectedSourceLang = entry.sourceLang
        selectedTargetLang = entry.targetLang
        sourceLangPill.customDisplayTitle = entry.sourceLang.shortDisplayName
        targetLangPill.customDisplayTitle = entry.targetLang.shortDisplayName
        rawSourceBeforeMerge = nil
        setSourceTextProgrammatically(entry.sourceText)
        sourceScrollView.contentView.scroll(to: .zero)
        sourceScrollView.reflectScrolledClipView(sourceScrollView.contentView)

        var missingCards: [TranslationResultCardView] = []
        if isParallelMode {
            for card in resultCards {
                card.isCollapsed = false
                if let hit = entry.result(forProfileID: card.profileID, providerName: card.titleLabel.stringValue) {
                    card.textView.string = hit.translatedText
                    card.badgeLabel.stringValue = "✓ \(L("历史"))"
                    card.hasFinishedResult = true
                    card.badgeLabel.textColor = MSnipUITheme.success
                    card.scrollView.contentView.scroll(to: .zero)
                    card.layoutCard()
                } else {
                    card.textView.string = ""
                    card.badgeLabel.stringValue = ""
                    card.hasFinishedResult = false
                    card.layoutCard()
                    missingCards.append(card)
                }
            }
        } else if let first = resultCards.first {
            let hit = entry.result(forProfileID: currentSingleEngineID) ?? entry.results.first
            first.isCollapsed = false
            first.titleLabel.stringValue = entry.mode.title
            first.textView.string = hit?.translatedText ?? entry.translatedText
            first.badgeLabel.stringValue = "✓ \(hit?.providerName ?? entry.providerName) · \(L("历史"))"
            first.hasFinishedResult = true
            first.badgeLabel.textColor = MSnipUITheme.success
            first.scrollView.contentView.scroll(to: .zero)
            first.layoutCard()
        }

        refreshDictionaryIfEligible(for: entry.sourceText, token: token)
        updateSourceMetaAndPlaceholder(autoResize: true)
        window?.makeKey()
        for card in missingCards {
            retranslateSingleCard(card)
        }
    }

    // MARK: - Helpers

    func activeResultCard() -> TranslationResultCardView? {
        if let key = selectedResultCardKey, let hit = resultCards.first(where: { $0.cardKey == key }) { return hit }
        return resultCards.first
    }

    /// 可复制 / 回填的译文：只取已完成的卡片，失败信息和流式中途的半截文字不能贴进用户的文档
    func activeResultText() -> String? {
        let candidates = [activeResultCard()].compactMap { $0 } + resultCards
        for card in candidates where card.hasFinishedResult {
            let s = card.textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { return s }
        }
        return nil
    }

    private func activeResultSucceeded() -> Bool {
        activeResultCard()?.hasFinishedResult == true
    }

    func resetResultCardsText(placeholder: String) {
        for card in resultCards {
            card.textView.string = placeholder
            card.badgeLabel.stringValue = ""
            card.hasFinishedResult = false
            card.layoutCard()
        }
    }

    func setSourceTextProgrammatically(_ text: String) {
        isApplyingProgrammaticSourceEdit = true
        sourceTextView.string = text
        isApplyingProgrammaticSourceEdit = false
    }

    func updateSourceMetaAndPlaceholder(autoResize: Bool) {
        let count = sourceTextView.string.count
        sourcePlaceholderLabel.isHidden = (count > 0)
        sourceCountLabel.stringValue = count > 0 ? L("%@ 字", count) : ""
        relayoutContent(autoAdjustHeight: autoResize)
    }

    func updatePasteBackButtonVisibility() {
        let canPasteBack = (sourceApp != nil && !(sourceApp?.isTerminated ?? true))
        pasteBackBtn.isHidden = !canPasteBack
        if let appName = sourceApp?.localizedName, !appName.isEmpty {
            pasteBackBtn.toolTip = L("将译文直接回填至「%@」的光标或选区处 (⌥↩)", appName)
        }
    }

    func syncSpeakingIndicators(activeOwnerID: String?) {
        let srcSpeaking = (activeOwnerID == "source")
        sourceSpeakBtn?.isToggledOn = srcSpeaking
        sourceSpeakBtn?.symbolName = srcSpeaking ? "stop.circle" : "speaker.wave.2"
        dictionaryCard?.setSpeaking(activeOwnerID == "dict")
        for card in resultCards {
            card.setSpeaking(activeOwnerID == card.cardKey)
        }
    }

    func showTemporaryHint(_ text: String) {
        copyFeedbackWork?.cancel()
        hintLabel.stringValue = text
        hintLabel.textColor = MSnipUITheme.success
        relayoutContent(autoAdjustHeight: false)
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.hintLabel.stringValue = L("↩ 翻译 · ⇧↩ 换行")
                self.hintLabel.textColor = ResultTheme.inkMuted
                self.relayoutContent(autoAdjustHeight: false)
            }
        }
        copyFeedbackWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    func adjustFontSize(_ step: Int) {
        editorFontSize = (step == 0) ? 13.5 : min(22.0, max(11.0, editorFontSize + CGFloat(step) * 1.5))
        applyFontSize(editorFontSize)
        onFontSizeChanged?(editorFontSize)
        relayoutContent(autoAdjustHeight: true)
    }

    func applyFontSize(_ size: CGFloat) {
        let font = NSFont.systemFont(ofSize: size)
        sourceTextView?.font = font
        if let para = sourceTextView?.defaultParagraphStyle {
            sourceTextView?.typingAttributes = [.font: font, .foregroundColor: ResultTheme.inkPrimary, .paragraphStyle: para]
        }
        for card in resultCards { card.applyFontSize(size) }
    }
}

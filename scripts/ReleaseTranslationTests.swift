// 仅在临时测试目录与 AppleNativeTranslator.swift 同文件编译，可在新版 macOS 上复测私有的 15.x 桥接。
import AppKit
import AVFoundation
import Carbon
import Translation

@main @MainActor
struct ReleaseTranslationTests {
    static func fail(_ reason: String) -> Never {
        fputs("❌ Release 回归失败：\(reason)\n", stderr)
        exit(1)
    }

    static func main() {
        if CommandLine.arguments.contains("--vision-worker") { ReleaseVisionTests.runWorker() }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let all = CommandLine.arguments.count == 1
                if all || CommandLine.arguments.contains("--recording") { try await ReleaseRecordingTests.run() }
                if all || CommandLine.arguments.contains("--overlay-copy") { await ReleaseOverlayCopyTests.run() }
                if all || CommandLine.arguments.contains("--vision") { try await ReleaseVisionTests.run() }
                guard all || CommandLine.arguments.contains("--translation") else { exit(0) }
                try checkConfig()
                checkWebSelection()
                checkSpeechVoices()
                checkDualPaneSpeech()
                await checkInputReplacement()
                if #available(macOS 15.0, *) { try await checkTranslation() }
                else { print("跳过原生翻译，需 macOS 15+") }
                exit(0)
            } catch { fail(error.localizedDescription) }
        }
        app.run()
    }

    /// 用系统 marker 表示本地样例的选区，不读取真实窗口、辅助功能权限或剪贴板。
    static func checkWebSelection() {
        typealias MakeMarker = @convention(c) (CFAllocator?, UnsafePointer<UInt8>, CFIndex) -> Unmanaged<CFTypeRef>
        typealias MakeRange = @convention(c) (CFAllocator?, CFTypeRef, CFTypeRef) -> Unmanaged<CFTypeRef>
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let marker = dlsym(handle, "AXTextMarkerCreate"), let range = dlsym(handle, "AXTextMarkerRangeCreate")
        else { print("跳过网页选区回归，当前系统不提供 marker 构造函数"); return }
        let makeMarker = unsafeBitCast(marker, to: MakeMarker.self)
        let makeRange = unsafeBitCast(range, to: MakeRange.self)
        let doc = "_helloWorldEnd_tail" as NSString
        let points = (0...doc.length).map { index -> CFTypeRef in
            var byte = UInt8(index)
            return makeMarker(nil, &byte, 1).takeRetainedValue()
        }
        func span(_ start: Int, _ end: Int) -> CFTypeRef {
            makeRange(nil, points[start], points[end]).takeRetainedValue()
        }
        func index(_ marker: CFTypeRef) -> Int? { points.firstIndex { CFEqual(marker, $0) } }
        var ranges: [(value: CFTypeRef, start: Int, end: Int)] = []
        var stalled = false
        var gap = 0
        var selection = span(1, 14)
        func query(_ key: String, _ argument: CFTypeRef?) -> CFTypeRef? {
            if key == "AXSelectedTextMarkerRange" { return selection }
            guard let argument else { return nil }
            switch key {
            case "AXTextMarkerRangeForUnorderedTextMarkers":
                guard let pair = argument as? [AnyObject], pair.count == 2,
                      let left = index(pair[0]), let right = index(pair[1]) else { return nil }
                let start = min(left, right), end = max(left, right)
                let value = span(start, end)
                ranges.append((value, start, end))
                return value
            case "AXNextParagraphEndTextMarkerForTextMarker":
                guard let i = index(argument) else { return nil }
                if i == 0 || stalled && i == 6 { return argument }
                return [6, 11, doc.length].first(where: { $0 > i }).map { points[$0] }
            case "AXUIElementForTextMarker": return index(argument) == 0 ? AXUIElementCreateApplication(getpid()) : nil
            case "AXTextMarkerRangeForUIElement": return span(1, 14)
            case "AXLengthForTextMarkerRange": return gap as NSNumber
            case "AXStringForTextMarkerRange":
                if gap != 0 { fail("容器起点早于选区时不应读取原文") }
                guard let r = ranges.first(where: { CFEqual($0.value, argument) }) else { return nil }
                if r.start < 1 || r.end > 14 { fail("读取了选区外的网页文字") }
                return doc.substring(with: NSRange(location: r.start, length: r.end - r.start)) as NSString
            default: return nil
            }
        }
        for (start, end) in [(1, 14), (14, 1), (0, 14), (14, 0), (3, 13)] {
            selection = span(start, end)
            let full = start != 3
            let raw = full ? "helloWorldEnd" : "lloWorldEn"
            let expected = full ? "hello\nWorld\nEnd" : "llo\nWorld\nEn"
            guard SelectionAXReader.paragraphText(raw, markers: span(start, end), query: query) == expected
            else { fail("网页段落还原失败 \(start) → \(end)") }
        }
        guard SelectionAXReader.paragraphText("helloWorldEnd", markers: span(1, 14), query: query) == nil
        else { fail("读取途中选区已变，不能沿用旧选区的段落") }
        selection = span(0, 14)
        gap = 1
        guard SelectionAXReader.paragraphText("helloWorldEnd", markers: selection, query: query) == nil
        else { fail("错误地扩大了网页选区") }
        gap = 0
        selection = span(1, 14)
        stalled = true
        guard SelectionAXReader.paragraphText("helloWorldEnd", markers: span(1, 14), query: query) == nil,
              SelectionAXReader.paragraphText("stale", markers: span(0, 14), query: query) == nil,
              SelectionAXReader.paragraphText("hello", markers: points[1], query: query) == nil,
              SelectionAXReader.paragraphText("hello", markers: span(1, 6), query: { _, _ in nil }) == nil
        else { fail("网页选区失效时应保留原文") }
        print("  ✓ 网页选区正反向、容器起点、局部选择与查询失败回退")
    }

    /// 使用本机可用声音与独立的内存偏好，只构造朗读请求，不播放、不下载或更改系统设置。
    static func checkSpeechVoices() {
        final class VoicePreferences: UserDefaults {
            var values: [String: Any] = [:]
            override func object(forKey key: String) -> Any? { values[key] }
        }
        let speaker = SpeechPronouncer()
        let prefs = VoicePreferences()
        let byLanguage = "SpokenContentDefaultVoiceSelectionsByLanguage"
        let quickSpeak = "QuickSpeakDefaultVoiceByLanguage"
        func voice(_ hint: String?, _ values: [String: Any] = [:]) -> String? {
            prefs.values = values
            return speaker.makeUtterance(text: "Hello world", preferredLanguageCode: hint, preferences: prefs)?.voice?.identifier
        }
        var checked = 0
        for (hint, language) in [("zh-Hans", "zh-CN"), ("zh-Hant", "zh-TW"), ("yue", "zh-HK"), ("en", "en-US")] {
            guard let system = AVSpeechSynthesisVoice(language: language),
                  SpeechVoiceSelector.isLanguageCompatible(system.language, for: language) else { continue }
            guard voice(hint) == system.identifier else { fail("朗读未采用系统对应语言的声音 \(hint)") }
            checked += 1
        }
        if let cantonese = AVSpeechSynthesisVoice(language: "zh-HK"),
           let mandarin = AVSpeechSynthesisVoice(language: "zh-TW"),
           SpeechVoiceSelector.isLanguageCompatible(cantonese.language, for: "yue"),
           SpeechVoiceSelector.isLanguageCompatible(mandarin.language, for: "zh-TW") {
            let wrong = [byLanguage: ["zh-HK": mandarin.identifier]]
            guard voice("yue", wrong) == cantonese.identifier else { fail("粤语误用普通话声音") }
        }
        if let standard = AVSpeechSynthesisVoice(language: "en-US"),
           let other = AVSpeechSynthesisVoice(language: "en-GB"), other.identifier != standard.identifier {
            let missing = "msnip.test.missing"
            let region = [byLanguage: ["en-GB": other.identifier]]
            let fallback = [byLanguage: ["en-US": missing, "en": other.identifier]]
            guard voice("en", region) == other.identifier else { fail("未采用指定的英语地区音色") }
            guard voice("en", [byLanguage: ["en": standard.identifier]]) == standard.identifier else {
                fail("切换朗读偏好后未重新选音")
            }
            guard voice("en", fallback) == other.identifier else { fail("地区音色失效后未尝试通用偏好") }
            guard voice("en", [byLanguage: ["en": missing], quickSpeak: ["en": other.identifier]]) == other.identifier else {
                fail("朗读音色失效后未尝试 QuickSpeak 偏好")
            }
            guard voice("en") == standard.identifier else { fail("删除朗读偏好后未恢复默认音色") }
            if let chinese = AVSpeechSynthesisVoice(language: "zh-CN") {
                guard voice("en", [byLanguage: ["en": chinese.identifier]]) == standard.identifier else {
                    fail("不能使用错误语种的朗读偏好")
                }
            }
            print("  ✓ 朗读偏好切换、失效回退和清除")
        }
        if checked > 0 { print("  ✓ 朗读采用系统对应音色（本机可用 \(checked)/4）") }
        else { print("  跳过系统音色比对（没有对应的本机声音）") }
    }

    /// 离屏核对实际传给朗读器的内容及按钮状态，不播放声音，不访问翻译服务。
    static func checkDualPaneSpeech() {
        let pane = OCRResultController()
        pane.ensureWindowCreated()
        pane.window?.delegate = nil
        pane.selectedSourceLang = .en
        pane.selectedTargetLang = .zhHans
        pane.textView.string = "🌍 Hello world"
        pane.transTextView.string = "你好，世界"
        pane.isTranslationActive = true
        pane.lastTranslatedSignature = pane.currentTranslationSignature()
        pane.relayoutContent()
        guard pane.speechRequest(translation: false)?.text == "🌍 Hello world",
              pane.speechRequest(translation: true)?.text == "你好，世界",
              pane.sourceSpeakBtn.isEnabled, pane.transSpeakBtn.isEnabled else { fail("双栏全文朗读不可用") }

        pane.textView.setSelectedRange(NSRange(location: 3, length: 5))
        pane.transTextView.setSelectedRange(NSRange(location: 3, length: 2))
        let source = pane.speechRequest(translation: false)
        let result = pane.speechRequest(translation: true)
        guard source?.text == "Hello", source?.language == "en", result?.text == "世界",
              result?.language == "zh-Hans" else { fail("双栏选区或朗读语种串栏") }
        pane.selectedTargetLang = .autoZhEn
        guard let automatic = pane.speechRequest(translation: true), automatic.language == nil else { fail("自动互译未按实际译文选音") }

        let line = OCRLineObservation(box: CGRect(x: 0.1, y: 0.3, width: 0.8, height: 0.2), text: "Image selection")
        pane.liveImageView.applyDocument(LiveTextDocument(observations: [line]), highlightBlocks: false)
        pane.window?.makeFirstResponder(pane.liveImageView)
        pane.liveImageView.selectAll(nil)
        guard pane.speechRequest(translation: false)?.text == line.text,
              pane.speechRequest(translation: true)?.text == "世界" else { fail("左图划词未局限于原文朗读") }
        pane.window?.makeFirstResponder(pane.textView)
        guard pane.speechRequest(translation: false)?.text == "Hello" else { fail("左图旧选区抢占了原文选区") }

        let speaker = pane.speechPronouncer
        speaker.onStateChanged?("source")
        guard pane.sourceSpeakBtn.symbolName == "stop.circle", !pane.transSpeakBtn.isToggledOn else { fail("原文朗读状态错误") }
        speaker.onStateChanged?("translation")
        guard !pane.sourceSpeakBtn.isToggledOn, pane.transSpeakBtn.accessibilityLabel() == L("停止") else { fail("切换译文未同步朗读状态") }
        speaker.onStateChanged?(nil)
        guard pane.transSpeakBtn.symbolName == "speaker.wave.2", !pane.transSpeakBtn.isToggledOn else { fail("朗读结束未复位") }

        pane.lastTranslatedSignature = nil
        pane.relayoutContent()
        guard !pane.transSpeakBtn.isEnabled, pane.speechRequest(translation: true) == nil else { fail("未完成的译文可以朗读") }
        pane.lastTranslationFailed = true
        pane.transTextView.string = "Error"
        guard pane.speechRequest(translation: true) == nil else { fail("朗读了翻译错误提示") }
        pane.applyRecognitionOutput(OCRRecognitionOutput(qrPayloads: ["barcode"], preservedText: "", mergedText: "", tableResult: nil))
        guard pane.sourceSpeakBtn.isHidden, pane.transSpeakBtn.isHidden,
              pane.speechRequest(translation: false) == nil else { fail("纯二维码不应出现朗读操作") }
        pane.toggleTranslationPane()
        pane.applyRecognitionOutput(OCRRecognitionOutput(qrPayloads: [], preservedText: "Hello\nworld", mergedText: "Hello world", tableResult: nil))
        pane.textView.string = ""
        pane.textView.didChangeText()
        guard !pane.sourceSpeakBtn.isEnabled else { fail("清空原文后仍可朗读") }
        pane.toggleMergeParagraphs()
        guard pane.sourceSpeakBtn.isEnabled, !pane.sourceSpeakBtn.isHidden,
              pane.speechRequest(translation: false)?.text == "Hello world" else { fail("合并段落恢复原文后无法朗读") }
        pane.teardownWindowState()
        guard speaker.onStateChanged == nil, speaker.activeOwnerID == nil else { fail("双栏关闭后朗读器未释放") }
        print("  ✓ 双栏原文、译文及实况划词朗读，切换、占位保护与关窗回收")
    }

    /// 使用真正的借用、等待、还原逻辑，所有按键只写入测试数组。
    static func checkInputReplacement() async {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        func put(_ text: String) {
            pb.clearContents()
            pb.setString(text, forType: .string)
        }
        let a = kVK_ANSI_A, c = kVK_ANSI_C, v = kVK_ANSI_V
        var keys: [Int] = [], current = true, pasted = ""
        var failAfterSelect = false, changeDuringCheck = false, selectLate = false
        var unreadable = false, foreignCopy = false, copyAfterPaste = false
        let input = SelectionTextGrabber.ReplacementInput(
            isCurrent: { current },
            verify: { all in
                await Task.yield()
                if changeDuringCheck { current = false }
                if unreadable { return .unreadable }
                return all && failAfterSelect ? .selectionChanged : nil
            },
            send: { key in
                keys.append(key)
                if key == c && keys == [c, a, c] { put("whole") }
                if key == c && foreignCopy {
                    put("outside")
                    pb.setString("test.other", forType: .init("org.nspasteboard.source"))
                }
                if key == a && selectLate { put("external") }
                if key == v {
                    pasted = pb.string(forType: .string) ?? ""
                    if copyAfterPaste { put("keep-new") }
                }
                return true
            }, bundleID: "test.input", board: pb, copyTimeout: 0.02)
        put("original")
        let clipped = await SelectionTextGrabber.copyFromFocusedInput(input, allowSelectAll: true)
        guard case .success(let clip) = clipped, clip.sourceText == "whole", clip.replacesWholeInput,
              keys == [c, a, c], pb.string(forType: .string) == "original", !SelectionTextGrabber.isBusy
        else { fail("复制无选区后的全选重试和剪贴板还原") }
        keys = []
        _ = await SelectionTextGrabber.copyFromFocusedInput(input, allowSelectAll: false)
        guard keys == [c], !SelectionTextGrabber.isBusy else { fail("复核时不得再次全选") }
        keys = []; foreignCopy = true
        let foreign = await SelectionTextGrabber.copyFromFocusedInput(input, allowSelectAll: true)
        guard case .failure = foreign, keys == [c], pb.string(forType: .string) == "outside"
        else { fail("不应使用或还原其他进程写入的剪贴板") }
        keys = []; foreignCopy = false; unreadable = true
        put("original")
        let failed = await SelectionTextGrabber.pasteTextLosslessly("result", selectAllFirst: false, into: input)
        guard failed == .unreadable, keys.isEmpty, pb.string(forType: .string) == "original"
        else { fail("复核原文失败仍写回") }
        unreadable = false
        keys = []; changeDuringCheck = true
        _ = await SelectionTextGrabber.pasteTextLosslessly("result", selectAllFirst: true, into: input)
        guard keys.isEmpty else { fail("异步复核期间切窗仍发出按键") }
        current = true; changeDuringCheck = false; failAfterSelect = true
        _ = await SelectionTextGrabber.pasteTextLosslessly("result", selectAllFirst: true, into: input)
        guard keys == [a], pb.string(forType: .string) == "original" else { fail("选区改变仍写回") }
        keys = []; failAfterSelect = false; selectLate = true
        _ = await SelectionTextGrabber.pasteTextLosslessly("result", selectAllFirst: true, into: input)
        guard keys == [a], pb.string(forType: .string) == "external" else { fail("覆盖了用户新复制的内容") }
        keys = []; selectLate = false
        let cancelled = Task { @MainActor in
            await SelectionTextGrabber.pasteTextLosslessly("result", selectAllFirst: true, into: input)
        }
        cancelled.cancel()
        _ = await cancelled.value
        guard keys.isEmpty, !SelectionTextGrabber.isBusy else { fail("取消后仍全选") }
        let result = await SelectionTextGrabber.pasteTextLosslessly("result", selectAllFirst: true, into: input)
        guard result == nil, keys == [a, v], pasted == "result", pb.string(forType: .string) == "external",
              !SelectionTextGrabber.isBusy else { fail("原地翻译写回和还原") }
        keys = []; copyAfterPaste = true
        _ = await SelectionTextGrabber.pasteTextLosslessly("next", selectAllFirst: false, into: input)
        guard keys == [v], pb.string(forType: .string) == "keep-new" else { fail("粘贴完成后覆盖了用户新复制的内容") }
        keys = []
        pb.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        _ = await SelectionTextGrabber.copyFromFocusedInput(input, allowSelectAll: true)
        guard keys.isEmpty, !SelectionTextGrabber.isBusy else { fail("不应借用带保密标记的剪贴板") }
        print("  ✓ 原地替换全选重试、切窗、选区变化、取消与并发复制保护")
    }

    static func checkConfig() throws {
        // 反例只存在于测试程序，防止误用未关闭反射的编译配置也显示通过。
        struct Probe { let field = 1 }
        guard Mirror(reflecting: Probe()).children.isEmpty else { fail("测试程序仍包含字段反射信息") }
        let key: WritableKeyPath<AppConfig, Bool> = \.selectionBubbleEnabled
        var config = AppConfig()
        config[keyPath: key].toggle()
        let saved = try JSONEncoder().encode(config)
        let restored = try JSONDecoder().decode(AppConfig.self, from: saved)
        guard restored[keyPath: key] == config[keyPath: key],
              AppleNativeTranslator.NativeError.unsupportedPair("en-zh").localizedDescription.contains("en-zh")
        else { fail("配置或 LocalizedError") }
        print("  ✓ AppConfig 编解码、WritableKeyPath、LocalizedError")
    }

    @available(macOS 15.0, *)
    static func checkTranslation() async throws {
        let en = Locale.Language(identifier: "en")
        let zh = Locale.Language(identifier: "zh-Hans")
        let availability = LanguageAvailability()
        _ = await availability.supportedLanguages
        let alreadyInstalled = await availability.status(from: en, to: zh) == .installed
        // 只验证真实视图能收到会话，不调用 prepareTranslation，不弹下载框。
        let panel = NSPanel(contentRect: NSRect(x: -2000, y: -2000, width: 2, height: 2),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        var receivedSession = false
        let view = NSHostingView(rootView: SystemTranslationTaskView(config: .init(source: en, target: zh)) { _ in
            receivedSession = true
        })
        panel.contentView = view
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        for _ in 0..<180 {
            if receivedSession { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard receivedSession else { fail("SwiftUI translationTask 没有回调") }
        print("  ✓ NSHostingView / translationTask")

        // 系统首次查询可能短暂返回 supported。交给生产代码判定，始终用遮罩阻止下载。
        panel.level = .screenSaver
        let lines = ["Hello world", "Thank you"]
        for attempt in 1...3 {
            do {
                let result = try await AppleNativeTranslator.translateBatch(
                    lines: lines, source: .en, target: .zhHans, hostWindow: panel
                )
                guard result.count == lines.count, result[0].contains("世界"), result[1].contains("谢") else {
                    fail("离线翻译未返回有序中译文")
                }
                print("  ✓ Apple 原生中英离线批量翻译")
                return
            } catch AppleNativeTranslator.NativeError.languagePackNotInstalled {
                if attempt < 3 { try await Task.sleep(nanoseconds: 1_000_000_000) }
            }
        }
        guard !alreadyInstalled, await availability.status(from: en, to: zh) == .supported,
              ProcessInfo.processInfo.environment["MSNIP_REQUIRE_OFFLINE"] != "1" else {
            fail("未能使用中英语言包完成翻译")
        }
        print("  ✓ 遮罩拒绝下载。跳过离线翻译（当前没有中英语言包）")
    }
}

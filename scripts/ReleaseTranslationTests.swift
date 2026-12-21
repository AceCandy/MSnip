// 仅在临时测试目录与 AppleNativeTranslator.swift 同文件编译，可在新版 macOS 上复测私有的 15.x 桥接。
import AppKit
import Carbon
import Translation

@main @MainActor
struct ReleaseTranslationTests {
    static func fail(_ reason: String) -> Never {
        fputs("❌ Release 回归失败：\(reason)\n", stderr)
        exit(1)
    }

    static func main() {
        if CommandLine.arguments.contains("--vision-worker") { ReleaseVisionTests.runBlockedWorker() }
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
                await checkInputReplacement()
                if #available(macOS 15.0, *) { try await checkTranslation() }
                else { print("跳过原生翻译，需 macOS 15+") }
                exit(0)
            } catch { fail(error.localizedDescription) }
        }
        app.run()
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

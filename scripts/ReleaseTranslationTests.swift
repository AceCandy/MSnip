// 仅在临时测试目录与 AppleNativeTranslator.swift 同文件编译，可在新版 macOS 上复测私有的 15.x 桥接。
import AppKit
import Translation

@main @MainActor
struct ReleaseTranslationTests {
    static func fail(_ reason: String) -> Never {
        fputs("❌ Release 回归失败：\(reason)\n", stderr)
        exit(1)
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let all = CommandLine.arguments.count == 1
                if all || CommandLine.arguments.contains("--recording") { try await ReleaseRecordingTests.run() }
                if all || CommandLine.arguments.contains("--overlay-copy") { ReleaseOverlayCopyTests.run() }
                guard all || CommandLine.arguments.contains("--translation") else { exit(0) }
                try checkConfig()
                if #available(macOS 15.0, *) { try await checkTranslation() }
                else { print("跳过原生翻译，需 macOS 15+") }
                exit(0)
            } catch { fail(error.localizedDescription) }
        }
        app.run()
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

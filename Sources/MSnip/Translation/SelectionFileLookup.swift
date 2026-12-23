import AppKit
import MSnipCore

/// 点击后才尝试本机索引查询。只查文件名，结束、超时或换选区时立即停止。
@MainActor
enum SelectionFileLookup {
    private typealias Choice = (window: AXUIElement, root: String)
    private static var previous: Choice?

    static func reset() { previous = nil }

    /// AX 与文件检查放在非主执行器上，只有需要运行循环的 Spotlight 查询回到主线程。
    private nonisolated static func find(_ input: SelectionRelativePath, pid: pid_t, scope: String, previous: Choice?) async
        -> (window: AXUIElement?, hits: [SelectionLocalPath], partial: Bool, direct: Bool)? {
        let context = SelectionAXReader.pathContext(pid: pid)
        guard !Task.isCancelled else { return nil }
        var preferred: String?
        if let previous, let window = context.window, CFEqual(window, previous.window) { preferred = previous.root }
        if var local = input.contextualMatches(document: context.document) {
            if let preferred, local.count == 2, local[1].url.path == preferred + input.suffix { local.swapAt(0, 1) }
            return (context.window, local, false, local.count == 1)
        }
        guard let found = await search(input, scope: scope), !Task.isCancelled else { return nil }
        let hits = input.indexedMatches(found.paths, scope: scope, preferredRoot: preferred)
        let direct = input.canOpenIndexedMatch(hits, partial: found.partial, hasDocument: context.document != nil)
        return (context.window, hits, found.partial, direct)
    }

    static func resolve(_ input: SelectionRelativePath, source: NSRunningApplication, anchor: NSView, reveal: Bool,
                        onDismiss: @escaping () -> Void, onPick: @escaping (SelectionLocalPath) -> Void) async {
        guard !Task.isCancelled else { return }
        guard source.isActive else { return onDismiss() }
        let result = await Self.find(input, pid: source.processIdentifier, scope: NSHomeDirectory(), previous: previous)
        guard !Task.isCancelled else { return }
        guard source.isActive, anchor.window != nil else { return onDismiss() }
        guard let (window, hits, partial, direct) = result else {
            onDismiss()
            ToastHUD.show(message: L("本机搜索未完成，请稍后重试"))
            return
        }
        if hits.isEmpty || (partial && hits.count == 1) {
            onDismiss()
            ToastHUD.show(message: input.path.hasPrefix("../") ? L("无法在当前项目中定位上级路径") :
                (partial ? L("同名文件过多，请多选几级目录") : L("未找到匹配的本机路径")))
            return
        }
        let title = input.fileName + input.location
        if hits.count == 1 {
            onDismiss()
            let file = hits[0]
            if direct { return onPick(file) }
            // 不确定的单个文件给出具体位置和显式操作，不用单行菜单，也不把路径写入日志。
            ToastHUD.show(message: title, subtitle: Self.folder(file),
                          actionTitle: reveal || file.isExecutableOrBundle ? L("在访达中显示") : L("打开"),
                          logFailure: false, essential: true, onAction: { onPick(file) })
            return
        }

        let overflow = partial || hits.count > SelectionRelativePath.menuLimit
        // 原生 NSMenu 跟踪期间会占用快捷键。复用工具条的非激活面板和异步选项弹窗。
        let picker = MSnipOptionPopover.shared
        (anchor.window as? RecordingDrawPanel)?.allowKey = true
        anchor.window?.makeKey()
        picker.showSingleSelect(
            anchoredTo: anchor, dark: GeekTheme.isDark, headerTitle: title,
            headerSubtitle: overflow ? L("同名文件过多，请多选几级目录") : nil,
            items: Self.choices(hits), minWidth: 218, maxWidth: 440, animates: false, onDidClose: onDismiss
        ) { index, _ in
            let selected = hits[index]
            if let window { previous = (window, String(selected.url.path.dropLast(input.suffix.count))) }
            onPick(selected)
        }
        if !picker.isActive { onDismiss() }
    }

    private static func folder(_ file: SelectionLocalPath) -> String {
        (file.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    static func choices(_ hits: [SelectionLocalPath]) -> [MSnipOptionItem] {
        hits.prefix(SelectionRelativePath.menuLimit).map { file in
            let directory = folder(file)
            return MSnipOptionItem(id: directory, title: directory, symbol: "folder")
        }
    }

    static func search(_ input: SelectionRelativePath, scope: String) async -> (paths: [String], partial: Bool)? {
        guard !Task.isCancelled, !input.path.hasPrefix("../"), scope.hasPrefix("/"), scope != "/" else { return nil }
        let query = NSMetadataQuery()
        query.searchScopes = [scope]
        query.predicate = NSPredicate(format: "%K == %@", NSMetadataItemFSNameKey, input.fileName)
        query.notificationBatchingInterval = 0.02
        guard query.start() else { return nil }
        defer { query.stop() }
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        while query.isGathering {
            guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        query.disableUpdates()
        let count = query.resultCount
        var paths: [String] = []
        for index in 0..<min(count, 1024) {
            if let item = query.result(at: index) as? NSMetadataItem,
               let path = item.value(forAttribute: NSMetadataItemPathKey) as? String {
                paths.append(path)
            }
        }
        return (paths, count > 1024)
    }
}

import CoreGraphics
import Foundation
import MSnipCore

func testSelectionActionBar() {
    testSelectionTrigger()
    testSelectionFileTargets()
    testSelectionEditorLinks()
    testRelativePathActions()
    testRelativePathLookup()
    testSelectionCopies()
    testSelectionParagraphs()
    // 1) 动作清单去重与空列表兜底
    check(SelectionActionKind.sanitized([]) == [.translate], "空动作列表应回退到默认翻译")
    let kinds = SelectionActionKind.allCases
    check(SelectionActionKind.sanitized(kinds + kinds.reversed()) == kinds, "重复选择所有动作应只保留第一次的顺序")
    check(
        SelectionActionKind.sanitized([.copy, .translate, .copy, .pin]) == [.copy, .translate, .pin],
        "动作清单应保持用户顺序并去除重复项"
    )
    let fullOrder = SelectionActionKind.fullOrder([.search, .translate, .search])
    check(
        fullOrder.count == SelectionActionKind.allCases.count && Array(fullOrder.prefix(2)) == [.search, .translate],
        "完整动作排序表应保留用户顺序并补齐全部未选动作，便于原位勾选不跳位"
    )
    let oldOrder = kinds.filter { $0 != .shelf }
    check(SelectionActionKind.fullOrder(oldOrder) == oldOrder + [.shelf] && !SelectionActionKind.defaultEnabled.contains(.shelf),
          "新增暂存动作不应改动已有顺序或默认勾选")
    check(SelectionActionResolver.resolvedActions(for: "#336699", configured: [.shelf, .copy]) == [.standard(.shelf), .standard(.copy)],
          "暂存色值时保留文本，不转成色卡")

    // 2) URL 检测：支持 https/http/www/常见顶级域名裸链，排除邮箱/本地路径/代码表达式/多词短语
    check(SelectionActionResolver.detectURL(in: "https://msnip.online/en/")?.absoluteString == "https://msnip.online/en/", "标准 HTTPS 链接应识别")
    check(SelectionActionResolver.detectURL(in: "(https://github.com/xy-tuoren/MSnip).")?.absoluteString == "https://github.com/xy-tuoren/MSnip", "带括号与末尾句号的链接应清洗后识别")
    check(SelectionActionResolver.detectURL(in: "www.apple.com/mac")?.absoluteString == "https://www.apple.com/mac", "www 开头裸链应补全 https")
    check(SelectionActionResolver.detectURL(in: "github.com/xy-tuoren/MSnip")?.absoluteString == "https://github.com/xy-tuoren/MSnip", "常见域名裸链应补全 https")
    check(SelectionActionResolver.detectURL(in: "alice@example.com") == nil, "邮箱不应识别为网页链接")
    check(SelectionActionResolver.detectURL(in: "/Users/xy/code/MSnip") == nil, "本地路径不应识别为网页链接")
    check(SelectionActionResolver.detectURL(in: "obj.method()") == nil, "代码调用表达式不应识别为链接")
    check(SelectionActionResolver.detectURL(in: "hello world.com") == nil, "含空格的多词短语不应识别为链接")
    check(SelectionActionResolver.detectURL(in: "github.com?tab=stars")?.absoluteString == "https://github.com?tab=stars",
          "裸域名的查询串应原样保留")
    for text in ["ReadMe.md", "src/index.html", "a..b.org", "repo.com@other.org", "test.com.bad", ".example.org"] {
        check(SelectionActionResolver.detectURL(in: text) == nil, "路径或异常域名不能当作网址：\(text)")
    }
    for text in ["www.example.cloud/src/main.swift", "EXAMPLE.ORG:8080/README.md", "「code.example.com/a/b?q=user@test.com」"] {
        check(SelectionActionResolver.detectURL(in: text) != nil, "路径不得抢占带查询、端口或子域名的网址：\(text)")
    }
    for link in ["https://example.org/?target=/Users", "(http://localhost:8080/#/Users)", "github.com?path=/Users",
                 "http://[::1]/?target=/Users", "https://intranet/?target=/Users", "github.com?author=a@b.org&path=/Users"] {
        var probed = false
        let result = SelectionActionResolver.detectLocalPath(in: link) { _ in
            probed = true
            return SelectionPathProbeResult(isDirectory: true)
        }
        check(!probed && result == nil, "完整网址不能触发本地路径探测")
        let injected = SelectionActionResolver.detectLocalPath(in: "/Users") { _ in .init(isDirectory: true) }
        let actions = SelectionActionResolver.resolvedActions(for: link, configured: [.openPath, .openLink, .pin], localPath: injected)
        if case .openURL = actions.first {
            check(actions.count == 2 && actions.last == .standard(.pin), "完整网址只提供链接和常规动作")
        } else {
            check(false, "选中网址时路径不得抢占打开链接")
        }
    }
    for text in ["file://fileserver/share?target=/Users", "请看 https://example.org/?p=/Users",
                 "file:///Users/test%00name", "/Volumes/../Users", "/vOLumes/NAS/test.png"] {
        var probed = false
        _ = SelectionActionResolver.detectLocalPath(in: text) { _ in probed = true; return nil }
        check(!probed, "不能从远程网址、异常文件网址或受限目录提取本地路径：\(text)")
    }

    // 3) 普通数字可划词，只有带 # 的十六进制数字才按色值处理。
    check(SelectionActionResolver.detectColor(in: "#3B82F6") != nil, "十六进制色值应识别")
    check(SelectionActionResolver.detectColor(in: "rgb(59, 130, 246)") != nil, "RGB 色值应识别")
    check(SelectionGestureFilter.isValidBubbleSelection("#123456"), "全数字十六进制色值应允许弹出划词栏")
    check(SelectionActionResolver.resolvedActions(for: "#123456", configured: [.pin]) == [.pinColor(RGBAColor(18, 52, 86))],
          "带 # 的六位数字仍应提供色卡")
    for text in ["add", "bad", "ABC", "decade", "123", "123456", "rgb(5,x,12,30)", "rgb(1,,2,3)", "rgb(256,0,1)"] {
        check(SelectionActionResolver.resolvedActions(for: text, configured: [.pin]) == [.standard(.pin)],
              "普通文字或无效色值不能把便签替换为色卡：\(text)")
    }
    check(SelectionActionResolver.detectColor(in: "  #aBc\n") == RGBAColor(170, 187, 204)
        && SelectionActionResolver.detectColor(in: "RGB(170, 187, 204)") == RGBAColor(170, 187, 204),
          "保留明确的短色值和大小写 RGB 识别")
    check(RGBAColor.parseColorString("ABC") == RGBAColor(170, 187, 204), "剪贴板贴图保留裸十六进制兼容")

    // 4) 上下文动作解析：勾选「打开链接」时遇链接显示打开链接（取消勾选则不显示），色值把「贴便签」升级为「贴色卡」或在未配贴便签时前置「贴色卡」
    let urlActions = SelectionActionResolver.resolvedActions(for: "https://msnip.online", configured: [.openLink, .translate, .copy])
    check(urlActions.count == 3, "勾选打开链接且选中链接时应显示打开链接按钮")
    if case .openURL(let u) = urlActions[0] {
        check(u.absoluteString == "https://msnip.online", "打开链接 URL 应匹配")
    } else {
        check(false, "首位应为 openURL 动作")
    }
    let urlDisabled = SelectionActionResolver.resolvedActions(for: "https://msnip.online", configured: [.translate, .copy])
    check(urlDisabled.count == 2 && !urlDisabled.contains(where: { if case .openURL = $0 { return true }; return false }),
          "取消勾选打开链接后选中网址不应再自动注入打开链接")
    let onlyContextOnPlain = SelectionActionResolver.resolvedActions(for: "Hello world", configured: [.openLink, .openPath])
    check(onlyContextOnPlain.isEmpty, "仅勾选上下文动作时选中普通文字应返回空列表（不弹条）")

    let colorWithPin = SelectionActionResolver.resolvedActions(for: "#3B82F6", configured: [.translate, .pin])
    check(colorWithPin.count == 2, "已有贴便签时选中色值应升级并置顶到首位且不重复")
    if case .pinColor(let c) = colorWithPin[0], case .standard(.translate) = colorWithPin[1] {
        check(c.formatted(as: .hex) == "#3B82F6", "色卡应置顶到首位且颜色精确匹配 HEX，其余常规动作保持排序")
    } else {
        check(false, "色值命中时首位应为 pinColor、次位为原排序常规动作: \(colorWithPin)")
    }

    let colorWithoutPin = SelectionActionResolver.resolvedActions(for: "#FF6600", configured: [.translate, .copy])
    check(colorWithoutPin == [.standard(.translate), .standard(.copy)], "取消勾选贴便签后选中色值不应再兜底注入贴色卡")

    // 5) 搜索引擎 URL 生成（自动压单行并编码特殊字符）
    let google = SelectionSearchEngine.google.searchURL(for: "Swift\n  AppKit & CoreGraphics")
    check(google?.absoluteString == "https://www.google.com/search?q=Swift%20AppKit%20%26%20CoreGraphics", "Google 搜索 URL 应压缩换行并转义 &")
    let bing = SelectionSearchEngine.bing.searchURL(for: "MSnip")
    check(bing?.absoluteString == "https://www.bing.com/search?q=MSnip", "Bing 搜索 URL 应正确")
    let baidu = SelectionSearchEngine.baidu.searchURL(for: "麦截")
    check(baidu?.absoluteString.hasPrefix("https://www.baidu.com/s?wd=") == true, "百度搜索 URL 应正确")

    // 6) 多按钮胶囊居中贴边定位（28pt 高，不溢出屏幕且不破坏原有单标定位）
    let vf = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let barFrame = SelectionBubblePlacement.frame(near: CGPoint(x: 700, y: 500), screenVisibleFrame: vf, bubbleSize: CGSize(width: 120, height: 28))
    check(abs(barFrame.midX - 700) <= 1 && barFrame.minY > 500, "多按钮动作胶囊应在光标正上方居中浮出")
    let topBar = SelectionBubblePlacement.frame(near: CGPoint(x: 700, y: 890), screenVisibleFrame: vf, bubbleSize: CGSize(width: 120, height: 28))
    check(topBar.maxY < 890, "靠近屏幕顶边时动作胶囊应翻转到光标下方")
    let edgeBar = SelectionBubblePlacement.frame(near: CGPoint(x: 10, y: 500), screenVisibleFrame: vf, bubbleSize: CGSize(width: 120, height: 28))
    check(edgeBar.minX >= 8, "靠近屏幕左边缘时动作胶囊不应裁切出屏")

    // 7) 解释与纠错在「自动互译」下应跟随界面语种，而不是把中文原文翻成英文解释
    let zhExplain = TranslationTaskMode.explain.llmPrompts(
        text: "自动剥离括号并排除邮箱", source: .auto, target: .autoZhEn, customSystemPrompt: "", interfaceLanguage: .simplifiedChinese
    )
    check(zhExplain.user.contains("Simplified Chinese") && !zhExplain.user.contains("English"), "简中界面下选中文点解释应用简体中文而非英文")
    let enExplain = TranslationTaskMode.explain.llmPrompts(
        text: "自动剥离括号并排除邮箱", source: .auto, target: .autoZhEn, customSystemPrompt: "", interfaceLanguage: .english
    )
    check(enExplain.user.contains("English"), "英文界面下自动互译解释应用英文")
    let jaExplain = TranslationTaskMode.explain.llmPrompts(
        text: "自动剥离括号", source: .auto, target: .ja, customSystemPrompt: "", interfaceLanguage: .simplifiedChinese
    )
    check(jaExplain.user.contains("Japanese"), "手动指定目标语种时解释仍应尊重目标语种")
    let zhGrammar = TranslationTaskMode.grammar.llmPrompts(
        text: "这句话有语病吗", source: .auto, target: .autoZhEn, customSystemPrompt: "", interfaceLanguage: .simplifiedChinese
    )
    check(zhGrammar.system.contains("Simplified Chinese") && zhGrammar.system.contains("original language"), "简中界面下纠错说明应用简体中文且保留原文语种")
    check(zhGrammar.system.contains("never answer questions"), "纠错提示词应防止把问句原文当作提问回答")

    // 7.1) 润色风格档位、防提问注入、模式温度与结果卡片轻量 Markdown 解析
    check(TranslationTaskMode.polish.preferredTemperature > TranslationTaskMode.explain.preferredTemperature
          && TranslationTaskMode.explain.preferredTemperature > TranslationTaskMode.translate.preferredTemperature,
          "润色温度应高于解释与翻译以提升改写自然度")
    check(TranslationTaskMode.explain.rendersRichMarkdown && TranslationTaskMode.grammar.rendersRichMarkdown
          && !TranslationTaskMode.translate.rendersRichMarkdown && !TranslationTaskMode.polish.rendersRichMarkdown,
          "仅解释与纠错结果启用 Markdown 富文本排版，翻译与润色保留原字符")
    let pNatural = TranslationTaskMode.polish.llmPrompts(text: "Can you check this?", source: .auto, target: .autoZhEn, customSystemPrompt: "", polishTone: .natural)
    let pConcise = TranslationTaskMode.polish.llmPrompts(text: "Can you check this?", source: .auto, target: .autoZhEn, customSystemPrompt: "", polishTone: .concise)
    let pPro = TranslationTaskMode.polish.llmPrompts(text: "Can you check this?", source: .auto, target: .autoZhEn, customSystemPrompt: "", polishTone: .professional)
    check(pNatural.system.contains("never answer questions") && pNatural.system.contains("URLs"), "润色提示词应防提问注入并保护格式/URL")
    check(pNatural.user != pConcise.user && pConcise.user != pPro.user && pNatural.user != pPro.user, "三种润色风格应生成差异化风格指令")

    let mdLines = ResultMarkdownParser.parse("### 标题\r\n`idempotent` 表示**幂等**\n- 第一点\n  * 子项\n```swift\nlet **x** = 1\n```\n**半截加粗 `未闭合")
    check(mdLines.count == 6, "围栏行应被剥离并正确解析 6 行结构，实际=\(mdLines.count)")
    check(mdLines[0] == .heading([.init(kind: .plain, text: "标题")]), "标题应去除 ### 前缀")
    check(mdLines[1] == .paragraph([
        .init(kind: .inlineCode, text: "idempotent"),
        .init(kind: .plain, text: " 表示"),
        .init(kind: .bold, text: "幂等")
    ]), "行内代码与加粗应准确切分")
    check(mdLines[2] == .bullet(indent: 0, spans: [.init(kind: .plain, text: "第一点")]), "一级列表应正确解析")
    check(mdLines[3] == .bullet(indent: 1, spans: [.init(kind: .plain, text: "子项")]), "缩进二级列表应保留层级")
    check(mdLines[4] == .codeLine("let **x** = 1"), "代码块内部符号应原样保留不被误拆")
    check(mdLines[5] == .paragraph([.init(kind: .plain, text: "**半截加粗 `未闭合")]), "流式未闭合标记应按普通文本保留不吞字")

    // 8) 划词本地路径识别：绝对路径、~/、file://、空格与反斜杠转义、:行号/#L行号、宽容提取、网络卷与脚本安全保护
    let mockFS: [String: SelectionPathProbeResult] = [
        "/Users/xy/code/MSnip/README.md": SelectionPathProbeResult(isDirectory: false),
        "/Users/xy/code/MSnip/Sources/MSnip/main.swift": SelectionPathProbeResult(isDirectory: false),
        "/Users/xy/Desktop/Screen Shot 2026.png": SelectionPathProbeResult(isDirectory: false),
        "/Users/xy/Library/Application Support/MSnip": SelectionPathProbeResult(isDirectory: true),
        "/Users/xy/scripts/deploy.sh": SelectionPathProbeResult(isDirectory: false, isExecutable: true),
        "/Applications/MSnip.app": SelectionPathProbeResult(isDirectory: true),
        "/usr/local/bin/customtool": SelectionPathProbeResult(isDirectory: false, isExecutable: true)
    ]
    let home = "/Users/xy"
    let probe: (String) -> SelectionPathProbeResult? = { mockFS[$0] }

    let mdHit = SelectionActionResolver.detectLocalPath(in: "`/Users/xy/code/MSnip/README.md`", homeDirectory: home, probe: probe)
    check(mdHit?.url.path == "/Users/xy/code/MSnip/README.md" && mdHit?.isDirectory == false && mdHit?.isImage == false && mdHit?.isExecutableOrBundle == false,
          "反引号包裹的绝对路径应准确识别为普通文件")

    let lineColHit = SelectionActionResolver.detectLocalPath(in: "Error at /Users/xy/code/MSnip/Sources/MSnip/main.swift:22:5.", homeDirectory: home, probe: probe)
    check(lineColHit?.url.path == "/Users/xy/code/MSnip/Sources/MSnip/main.swift"
          && lineColHit?.sourceLocation?.line == 22 && lineColHit?.sourceLocation?.column == 5,
          "宽容提取应分离前后提示语、:行号:列号与句末句点")

    let fileURLHit = SelectionActionResolver.detectLocalPath(in: "file:///Users/xy/code/MSnip/README.md#L10-L20", homeDirectory: home, probe: probe)
    check(fileURLHit?.url.path == "/Users/xy/code/MSnip/README.md" && fileURLHit?.sourceLocation?.line == 10,
          "file:// 链接应分离 #L 行号锚点并保留首行")
    check(SelectionActionResolver.detectLocalPath(in: "见 file:///Users/xy/code/MSnip/README.md", probe: probe)?.url == fileURLHit?.url,
          "保留说明文字里完整的本地 file URL")

    let imgSpaceHit = SelectionActionResolver.detectLocalPath(in: "请看~/Desktop/Screen Shot 2026.png。", homeDirectory: home, probe: probe)
    check(imgSpaceHit?.url.path == "/Users/xy/Desktop/Screen Shot 2026.png" && imgSpaceHit?.isImage == true,
          "宽容提取含空格的 ~/ 图片路径应识别且标记 isImage")
    for text in [#"截图 ~/Desktop/Screen\ Shot\ 2026.png 在这里"#, #"请看（~/Desktop/Screen Shot 2026.png）"#,
                 "missing /tmp/absent, next FILE:///Users/xy/Desktop/Screen%20Shot%202026.png"] {
        check(SelectionActionResolver.detectLocalPath(in: text, homeDirectory: home, probe: probe) == imgSpaceHit,
              "保留嵌入说明文字的终端转义、引号和文件网址：\(text)")
    }

    let escapedDirHit = SelectionActionResolver.detectLocalPath(in: "/Users/xy/Library/Application\\ Support/MSnip", homeDirectory: home, probe: probe)
    check(escapedDirHit?.url.path == "/Users/xy/Library/Application Support/MSnip" && escapedDirHit?.isDirectory == true,
          "终端反斜杠转义空格路径应识别为文件夹")

    let shHit = SelectionActionResolver.detectLocalPath(in: "~/scripts/deploy.sh", homeDirectory: home, probe: probe)
    check(shHit?.isExecutableOrBundle == true, "Shell 脚本应标记为可执行安全降级")

    let appHit = SelectionActionResolver.detectLocalPath(in: "/Applications/MSnip.app", homeDirectory: home, probe: probe)
    check(appHit?.isExecutableOrBundle == true, ".app 应用包应标记为安全降级（仅在访达定位）")

    let binHit = SelectionActionResolver.detectLocalPath(in: "/usr/local/bin/customtool", homeDirectory: home, probe: probe)
    check(binHit?.isExecutableOrBundle == true, "无后缀可执行二进制文件应标记为安全降级")

    check(SelectionActionResolver.detectLocalPath(in: "/", homeDirectory: home, probe: { _ in SelectionPathProbeResult(isDirectory: true) }) == nil,
          "单独斜杠 / 不应误识别为路径")
    check(SelectionActionResolver.detectLocalPath(in: "/Volumes/NAS/movie.mp4", homeDirectory: home, probe: { _ in SelectionPathProbeResult(isDirectory: false) }) == nil,
          "/Volumes/ 网络卷路径应直接跳过防卡顿")
    check(SelectionActionResolver.detectLocalPath(in: "Sources/MSnip/main.swift", homeDirectory: home, probe: probe) == nil,
          "纯相对路径不应猜测根目录")
    check(SelectionActionResolver.detectLocalPath(in: "https://msnip.online/Users/xy/code/MSnip/README.md", homeDirectory: home, probe: probe) == nil,
          "HTTPS 链接中的路径段不应误识别为本地文件")

    // 9) 本地路径上下文动作组装：命中专属动作自动置顶到最左（即便用户将其拖至靠后位置），其余常规按钮保持拖动顺序
    let imgActions = SelectionActionResolver.resolvedActions(for: "~/Desktop/Screen Shot 2026.png", configured: [.copy, .translate, .openPath, .pin], localPath: imgSpaceHit)
    check(imgActions.count == 5, "图片路径应置顶打开文件/访达/贴图到桌面，其余常规按钮保留顺序且不重复")
    if case .openFile(_, let isDir) = imgActions[0], !isDir,
       case .revealInFinder = imgActions[1],
       case .pinImageFile = imgActions[2],
       case .standard(.copy) = imgActions[3],
       case .standard(.translate) = imgActions[4] {
        check(true, "即便把打开路径与贴便签拖在后面，命中图片路径时最匹配组仍置顶、常规组保持用户顺序")
    } else {
        check(false, "图片路径混合排序异常: \(imgActions)")
    }

    let urlDraggedLast = SelectionActionResolver.resolvedActions(for: "https://msnip.online", configured: [.speak, .copy, .openLink])
    if urlDraggedLast.count == 3,
       case .openURL = urlDraggedLast[0],
       case .standard(.speak) = urlDraggedLast[1],
       case .standard(.copy) = urlDraggedLast[2] {
        check(true, "把打开链接拖到末尾时，命中网址仍应置顶最前、其余按用户顺序排在后面")
    } else {
        check(false, "网址置顶混合排序异常: \(urlDraggedLast)")
    }

    let imgWithoutPin = SelectionActionResolver.resolvedActions(for: "~/Desktop/Screen Shot 2026.png", configured: [.openPath, .copy, .translate], localPath: imgSpaceHit)
    check(!imgWithoutPin.contains(where: { if case .pinImageFile = $0 { return true }; return false }),
          "取消勾选贴便签后选中图片路径不应再兜底注入贴图到桌面")

    let pathDisabled = SelectionActionResolver.resolvedActions(for: "~/Library/Application Support/MSnip", configured: [.copy, .translate], localPath: escapedDirHit)
    check(pathDisabled == [.standard(.copy), .standard(.translate)], "取消勾选打开本地路径后不应再注入文件/文件夹图标")

    let dirActions = SelectionActionResolver.resolvedActions(for: "~/Library/Application Support/MSnip", configured: [.openPath, .copy], localPath: escapedDirHit)
    if dirActions.count == 2, case .openFile(_, let isDir) = dirActions[0], isDir {
        check(true, "文件夹路径应只前置 1 个打开文件夹动作")
    } else {
        check(false, "文件夹路径动作异常: \(dirActions)")
    }

    let scriptActions = SelectionActionResolver.resolvedActions(for: "~/scripts/deploy.sh", configured: [.openPath, .copy], localPath: shHit)
    if scriptActions.count == 2, case .revealInFinder = scriptActions[0] {
        check(true, "可执行脚本路径应只前置在访达中显示，绝不一键执行")
    } else {
        check(false, "可执行脚本路径安全降级异常: \(scriptActions)")
    }

    // 10) 多选下拉快速选择（⇧ + 点击范围连选/取消、无锚点直选、上限截断、下限保底与 ⌘A 全选/精简切换）
    let sampleEntries: [MultiSelectRangePlanner.Entry] = [
        .init(id: "a", isSelected: true),
        .init(id: "b", isSelected: true),
        .init(id: "c", isSelected: false),
        .init(id: "d", isSelected: false),
        .init(id: "e", isSelected: false),
        .init(id: "f", isSelected: false)
    ]
    let anchorC = MultiSelectRangePlanner.Anchor(id: "c", row: 2, targetSelected: true)
    let afterCheckC: [MultiSelectRangePlanner.Entry] = [
        .init(id: "a", isSelected: true),
        .init(id: "b", isSelected: true),
        .init(id: "c", isSelected: true),
        .init(id: "d", isSelected: false),
        .init(id: "e", isSelected: false),
        .init(id: "f", isSelected: false)
    ]
    let rangeDown = MultiSelectRangePlanner.rangeBatch(entries: afterCheckC, targetRow: 5, anchor: anchorC)
    check(rangeDown?.ids == ["d", "e", "f"] && rangeDown?.targetSelected == true,
          "点选 c 后 Shift+点 f 应一次勾选 d/e/f，实际=\(String(describing: rangeDown))")

    let rangeCapped = MultiSelectRangePlanner.rangeBatch(entries: afterCheckC, targetRow: 5, anchor: anchorC, maxSelection: 4)
    check(rangeCapped?.ids == ["d"] && rangeCapped?.targetSelected == true,
          "带上限 maxSelection=4 时范围连选应精准截断至 4 项，实际=\(String(describing: rangeCapped))")

    let noAnchorCheck = MultiSelectRangePlanner.rangeBatch(entries: sampleEntries, targetRow: 4, anchor: nil)
    check(noAnchorCheck?.ids == ["c", "d", "e"] && noAnchorCheck?.targetSelected == true,
          "刚打开无锚点直接 Shift+点未勾项 e 应从首个未勾项 c 起连选，实际=\(String(describing: noAnchorCheck))")

    let allSelected = sampleEntries.map { MultiSelectRangePlanner.Entry(id: $0.id, isSelected: true) }
    let rangeUncheck = MultiSelectRangePlanner.rangeBatch(entries: allSelected, targetRow: 0, anchor: .init(id: "f", row: 5, targetSelected: false))
    check(rangeUncheck?.ids == ["a", "b", "c", "d", "e"] && rangeUncheck?.targetSelected == false,
          "全选后反向 Shift 取消全范围应保留至少 1 项不清空，实际=\(String(describing: rangeUncheck))")

    let selectAll = MultiSelectRangePlanner.toggleSelectAllBatch(entries: sampleEntries, maxSelection: 5)
    check(selectAll?.ids == ["c", "d", "e"] && selectAll?.targetSelected == true,
          "⌘A 在未选满时应一键按序选至上限 5 项，实际=\(String(describing: selectAll))")

    let collapseAll = MultiSelectRangePlanner.toggleSelectAllBatch(entries: allSelected)
    check(collapseAll?.ids == ["b", "c", "d", "e", "f"] && collapseAll?.targetSelected == false,
          "⌘A 在已全选时应保留首项并收起其余 5 项，实际=\(String(describing: collapseAll))")
}

private func testSelectionTrigger() {
    typealias Read = SelectionReading
    let word = Read.text("麦截", range: NSRange(location: 0, length: 2))
    let next = Read.text("麦截", range: NSRange(location: 8, length: 2))
    func step(_ before: Read, _ after: Read, clicks: Int = 1, final: Bool = true,
              differentElement: Bool = false) -> SelectionBubbleStep {
        SelectionGestureFilter.bubbleStep(before: before, after: after, clickCount: clicks,
                                         differentElement: differentElement, final: final)
    }
    check(step(.empty, word, final: false) == .show, "新选中的短词第一次读到就展示")
    check(step(word, next) == .show, "同一单词出现在不同范围也要触发")
    check(step(word, word, differentElement: true) == .show, "不同文本框同一范围的相同文字也要触发")
    let firstLine = CGRect(x: 90, y: 300, width: 40, height: 18)
    let secondLine = firstLine.offsetBy(dx: 0, dy: 22)
    check(step(.text("x", bounds: firstLine), .text("x", bounds: secondLine)) == .show, "网页只返回字框时能区分同词")
    check(step(word, word, final: false) == .retry && step(word, word) == .stop, "旧选区重试后不应模拟复制")
    check(step(word, word, clicks: 2) == .show && step(word, word, clicks: 3) == .show, "双击三击允许重新选中原词")
    check(step(.blocked, word) == .stop && step(word, .blocked, final: false) == .stop, "任一端命中受保护控件都停止")
    check(step(word, .empty, final: false) == .retry && step(word, .empty) == .stop, "明确无选区不得触发复制")
    check(step(.unavailable, .unavailable, final: false) == .retry && step(.unavailable, .unavailable) == .fallback,
          "辅助功能确实不可用才允许进一步判断剪贴板")
    let changes = "12-17(+203) → 12-18(+32) → 12-19(+37)"
    for text in [changes, "0", "123", "1234", "123456", "#6", "#74", "2026/12/19", "18:30", "1.5.2",
                 "¥1,234.00", "-3.50%", "+86 138 0000 0000", "192.168.0.1:8080", "3+5=8", "１２３", "١٢٣", "①"] {
        check(step(.empty, .text(text), final: false) == .show && SelectionGestureFilter.isValidBubbleSelection(text),
              "辅助功能和剪贴板取到的数字选区都应显示工具条：\(text)")
        check(SelectionActionResolver.resolvedActions(for: text, configured: [.openLink, .openPath, .copy, .pin, .shelf])
              == [.standard(.copy), .standard(.pin), .standard(.shelf)], "数字选区保留普通动作，不误判链接、路径或色值：\(text)")
    }
    check(step(.text(changes), .text(changes)) == .stop && step(.text("42"), .text("42"), clicks: 2) == .show,
          "数字也要区分未变化的旧选区和主动双击")
    check(step(.blocked, .text("123456")) == .stop, "受保护控件中的数字不能触发划词")
    for text in ["", "  \n\t", "---", "→ (+) %", "¥", "🙂", "❤️", "\u{FE0F}", "\u{200B}"] {
        check(step(.empty, .text(text)) == .stop, "空白、纯符号和不可见字符不弹工具条也不借剪贴板取词")
    }
    check(SelectionGestureFilter.isIgnoredChromeRole("AXImage") && SelectionGestureFilter.isIgnoredChromeRole("AXSplitter"),
          "拖动图片、拖动分隔栏不取词")
    check(SelectionGestureFilter.shouldInspect(dragDistance: 6, durationSeconds: 0.04, clickCount: 1,
                                               hasDisqualifyingModifiers: false), "快速拖选单字仍然可用")

    let vf = CGRect(x: -1400, y: -200, width: 1400, height: 900)
    let bar = CGSize(width: 148, height: 28)
    let selection = CGRect(x: -540, y: 320, width: 285, height: 90)
    func place(_ point: CGPoint, _ bounds: CGRect?) -> CGRect {
        SelectionBubblePlacement.frame(near: point, screenVisibleFrame: vf, bubbleSize: bar, selection: bounds)
    }
    let upper = place(CGPoint(x: -442, y: 405), selection)
    let lower = place(CGPoint(x: -438, y: 327), selection)
    check(upper.minY > selection.maxY && lower.maxY < selection.minY, "多行选区贴近松手一端，工具条不得遮挡选中文字")
    let edge = selection.offsetBy(dx: 230, dy: 280)
    let flipped = place(CGPoint(x: -25, y: 686), edge)
    check(vf.contains(flipped) && flipped.maxY < edge.minY, "贴近副屏顶角时翻到选区下方并留在屏内")
    let mouse = CGPoint(x: -920, y: 0)
    check(place(mouse, .zero) == place(mouse, nil) && place(mouse, selection) == place(mouse, nil),
          "空字框或与鼠标相距太远的字框不改变默认定位")
    let tall = CGRect(x: -860, y: -200, width: 90, height: 900)
    let side = place(CGPoint(x: -780, y: 2), tall)
    check(vf.contains(side) && !side.intersects(tall), "整屏窄列选区上下无空间时避到侧面")

    // 位置（上方/下方）与小图标收起形态正交组合 + 悬停展开
    let singleLine = CGRect(x: -540, y: 360, width: 180, height: 22)
    let aboveSingle = SelectionBubblePlacement.frame(near: CGPoint(x: -370, y: 370), screenVisibleFrame: vf, bubbleSize: bar, selection: singleLine, mode: .above)
    let belowSingle = SelectionBubblePlacement.frame(near: CGPoint(x: -370, y: 370), screenVisibleFrame: vf, bubbleSize: bar, selection: singleLine, mode: .below)
    check(aboveSingle.minY > singleLine.maxY && belowSingle.maxY < singleLine.minY, "单行选区上方模式在上方，下方模式应落在选区正下方")
    let belowUpward = SelectionBubblePlacement.frame(near: CGPoint(x: -442, y: 405), screenVisibleFrame: vf, bubbleSize: bar, selection: selection, mode: .below)
    check(belowUpward.maxY < selection.minY, "下方模式即使从下往上拖选也应优先落在选区下方")
    let belowNoSel = SelectionBubblePlacement.frame(near: CGPoint(x: -700, y: 300), screenVisibleFrame: vf, bubbleSize: bar, selection: nil, mode: .below)
    check(belowNoSel.maxY < 300, "无字框时下方模式应落在光标正下方")
    let bottomLine = CGRect(x: -540, y: -190, width: 180, height: 22)
    let belowFlip = SelectionBubblePlacement.frame(near: CGPoint(x: -370, y: -180), screenVisibleFrame: vf, bubbleSize: bar, selection: bottomLine, mode: .below)
    check(vf.contains(belowFlip) && belowFlip.minY > bottomLine.maxY, "下方模式贴近屏幕底边空间不足时自动翻回上方")

    let dotSize = CGSize(width: 26, height: 26)
    let dotBelow = SelectionBubblePlacement.frame(near: CGPoint(x: -370, y: 370), screenVisibleFrame: vf, bubbleSize: dotSize, selection: singleLine, mode: .below, compact: true)
    let dotAbove = SelectionBubblePlacement.frame(near: CGPoint(x: -370, y: 370), screenVisibleFrame: vf, bubbleSize: dotSize, selection: singleLine, mode: .above, compact: true)
    check(dotBelow.minX >= -370 && dotBelow.maxY < singleLine.minY && vf.contains(dotBelow), "下方+小图标应落在光标右下侧且不遮挡选区")
    check(dotAbove.minX >= -370 && dotAbove.minY > singleLine.maxY && vf.contains(dotAbove), "上方+小图标应落在光标右上侧且不遮挡选区")
    let multiTall = CGRect(x: -540, y: 200, width: 280, height: 220)
    let multiUpDot = SelectionBubblePlacement.frame(near: CGPoint(x: -440, y: 410), screenVisibleFrame: vf, bubbleSize: dotSize, selection: multiTall, mode: .below, compact: true)
    check(abs(multiUpDot.maxY - 410) < 40 && multiUpDot.maxY < 410, "多行从下往上划选时小图标应紧贴松手光标，不得跳去段落底端")
    let rightDot = SelectionBubblePlacement.frame(near: CGPoint(x: -10, y: 370), screenVisibleFrame: vf, bubbleSize: dotSize, selection: nil, mode: .below, compact: true)
    check(rightDot.maxX < -10 && vf.contains(rightDot), "小图标靠屏幕右边时自动翻到光标左侧")
    let expandedCenter = SelectionBubblePlacement.expandedFrame(fromDot: dotBelow, barSize: bar, anchorOffsetX: 78, screenVisibleFrame: vf)
    check(abs((expandedCenter.minX + 78) - dotBelow.midX) <= 0.5 && expandedCenter.minX < dotBelow.minX
          && expandedCenter.maxX > dotBelow.maxX && expandedCenter.contains(dotBelow) && vf.contains(expandedCenter),
          "小图标展开时应将主图标中心锚定在原小标正中并向左右两边展开")
    let rawOrder: [SelectionResolvedAction] = [
        .openURL(URL(string: "https://example.com")!), .standard(.translate), .standard(.copy), .standard(.search), .standard(.pin)
    ]
    let centered = SelectionBubblePlacement.centeredExpansionOrder(for: rawOrder)
    check(centered.actions[centered.primaryIndex] == rawOrder[0] && centered.primaryIndex == 2
          && centered.actions == [rawOrder[4], rawOrder[2], rawOrder[0], rawOrder[1], rawOrder[3]],
          "收起态首图标（最匹配上下文动作）展开后应居中，其余动作按优先级交替铺向两侧: \(centered)")
    let twoCtxOrder: [SelectionResolvedAction] = [
        .openFile(URL(fileURLWithPath: "/tmp/a.png"), isDirectory: false),
        .pinImageFile(URL(fileURLWithPath: "/tmp/a.png")),
        .standard(.translate), .standard(.copy)
    ]
    let centeredCtx = SelectionBubblePlacement.centeredExpansionOrder(for: twoCtxOrder)
    check(centeredCtx.actions[centeredCtx.primaryIndex] == twoCtxOrder[0]
          && centeredCtx.actions[centeredCtx.primaryIndex + 1] == twoCtxOrder[1],
          "多个上下文动作展开后应保持紧邻在中央，避免拆散分隔线")
    let nearRightDot = CGRect(x: -34, y: 320, width: 26, height: 26)
    let expandedRightEdge = SelectionBubblePlacement.expandedFrame(fromDot: nearRightDot, barSize: bar, anchorOffsetX: 78, screenVisibleFrame: vf)
    check(expandedRightEdge.contains(nearRightDot) && vf.contains(expandedRightEdge),
          "靠右边缘居中展开空间不足时自动内收且仍覆盖原小标")
    let nearLeftDot = CGRect(x: vf.minX + 8, y: 320, width: 26, height: 26)
    let expandedLeftEdge = SelectionBubblePlacement.expandedFrame(fromDot: nearLeftDot, barSize: bar, anchorOffsetX: 78, screenVisibleFrame: vf)
    check(expandedLeftEdge.contains(nearLeftDot) && vf.contains(expandedLeftEdge),
          "靠左边缘居中展开空间不足时自动内收且仍覆盖原小标")
}

private func testRelativePathActions() {
    let selected = SelectionActionResolver.resolvedActions(for: "en/vs/snipaste-mac/", configured: [.openPath])
    check(selected.count == 1 && selected.first?.title == L("查找本机路径") + " · snipaste-mac",
          "相对路径的悬停提示和旁白应明确表示需要查找")
    check(SelectionActionResolver.resolvedActions(for: "/en/vs/snipaste-mac/", configured: [.openPath]).isEmpty,
          "绝对路径不存在时不能去掉根斜线猜测相对路径")
    for text in ["Sources/MSnip/main.swift", "./scripts/bundle.sh", "../Resources/Icon.png",
                 "README.md", "main.swift:183", "src/main.ts:12:5", "文档/使用指南.md", "Sources/MSnip/",
                 "./output", ".gitignore", "images/Screen Shot.png", "「src/index.js#L20」",
                 "main.swift#L2-L10", "docs/说明.md:3:8.", "「My Files/test.md」", #"my\ files/test.md"#] {
        let items = SelectionActionResolver.resolvedActions(for: text, configured: [.copy, .openPath, .pin])
        check(items.count == 3 && items[0].isContextInjected && items[1] == .standard(.copy) && items[2] == .standard(.pin),
              "相对路径仅增加一个置顶的文件动作，保留便签与复制：\(text)")
        check(SelectionActionResolver.resolvedActions(for: text, configured: [.copy, .pin]) == [.standard(.copy), .standard(.pin)],
              "取消打开路径后不提供相对路径搜索")
    }
    for text in ["", ".", "..", "foo", "a/b", "and/or", "输入 / 输出", "2026/12/17", "1.2.3",
                 "obj.method", "item.id", "main.swift()", "user@site.com", "https://example.org/src/main.swift",
                 "github.com/Sources/main.swift", "file://server/test.md", "/Users/Demo/test.md", "~/code/App.swift",
                 "src//a.swift", "src/../a.swift", "src/a.swift?x=y", "src/*.swift", "foo | cat.txt", "cat file.txt",
                 "a\nb.swift", "dir/a\0.swift", "main.swift:bad", "x.swift; rm", "C:\\code\\example.swift",
                 "main.swift#L--", "main.swift#LL", "read file.txt。", "a/./main.swift", "./../escape.md",
                 "src/value * 4.js", "swift init README.md,", "2026/12/17/", "0/1.0", "src/" + String(repeating: "a", count: 256) + ".swift"] {
        check(SelectionActionResolver.resolvedActions(for: text, configured: [.openPath]).isEmpty,
              "普通文字、网址、绝对路径和异常选区不能作为相对路径：\(text)")
    }
    for path in ["文档/Users/README.md", "./scripts/bundle.sh", "src/main.swift:18", "../README.md",
                 "Sources/MSnip/Translation/AppleNativeTranslator.swift:4-35"] {
        var count = 0
        _ = SelectionActionResolver.detectLocalPath(in: path) { _ in count += 1; return nil }
        check(count == 0, "划词时不应把相对路径的一部分当作绝对路径探测：\(path)")
    }
}

private func testSelectionEditorLinks() {
    let name = "Sources/MSnip/Translation/AppleNativeTranslator.swift"
    let selection = name + ":4-35"
    let actions = SelectionActionResolver.resolvedActions(for: selection, configured: [.openPath, .copy])
    guard case .openRelativePath(let input) = actions.first else {
        return check(false, "划选源码行范围必须提供查找路径动作")
    }
    check(input.path == name && input.location == ":4-35" && actions.last == .standard(.copy),
          "去掉行范围搜索，候选提示仍显示完整范围")
    let path = "/Users/Test/" + name
    func detect(_ raw: String) -> SelectionLocalPath? {
        SelectionActionResolver.detectLocalPath(in: raw, homeDirectory: "/Users/Test") {
            $0 == path ? .init(isDirectory: false) : nil
        }
    }
    for suffix in [":4", ":4-35", "#L4", "#L4-35", "#l4-l35", "#L4-L35"] {
        let current = detect("~/" + name + suffix)?.sourceLocation
        check(current?.line == 4 && current?.column == 1, "源码引用应定位到范围首行而非将结束行当作列号：\(suffix)")
    }
    for suffix in ["", ":0", ":4:0", ":4-2", "#L4-L0", ":2147483648", ":5:99999999999999"] {
        let current = detect(path + suffix)
        check(current?.url.path == path && current?.sourceLocation == nil, "无有效行列时只打开原文件：\(suffix)")
    }
    for suffix in [":4-", ":4--5", ":4-5:6", ":4:5:6", ":4?foo", ":4&line=6", "#L4:3"] {
        check(SelectionRelativePath(name + suffix) == nil, "无效后缀不能产生跳转：\(suffix)")
    }
    let literal = SelectionActionResolver.detectLocalPath(in: path + ":4") { _ in .init(isDirectory: false) }
    check(literal?.url.path == path + ":4" && literal?.sourceLocation == nil, "存在同名文件时，冒号和数字优先作为文件名")
    let encoded = SelectionActionResolver.detectLocalPath(in: "file://" + path + "%23L4") { _ in .init(isDirectory: false) }
    check(encoded?.url.path == path + "#L4" && encoded?.sourceLocation == nil, "URL 编码的井号属于文件名")
    check(detect("file://" + path + "%23L4") == nil && detect("file://" + path + "%3A4") == nil,
          "编码后的文件名不存在时不能回退到其他文件")
    check(detect("file://" + path + ":4-35")?.sourceLocation?.line == 4,
          "文件网址保留未编码的行范围")
    guard let position = detect(path + ":12:7")?.sourceLocation else {
        return check(false, "绝对路径命中后仍应保留行号和列号")
    }
    let file = URL(fileURLWithPath: "/tmp/A B/中文+%#&column=9?.swift", isDirectory: false)
    for (id, scheme) in [("com.todesktop.230313mzl4w4u92", "cursor"), ("com.anysphere.cursor", "cursor"),
                         ("com.microsoft.VSCode", "vscode"), ("com.microsoft.VSCodeInsiders", "vscode-insiders"),
                         ("com.vscodium", "vscodium"), ("com.exafunction.windsurf", "windsurf")] {
        let link = position.editorURL(for: file, bundleID: id)
        check(link?.scheme == scheme && link?.host == "file" && link?.path == file.path + ":12:7"
              && link?.query == nil && link?.fragment == nil, "编辑器文件协议应保留真实文件名及行列：\(scheme)")
    }
    for (id, scheme) in [("intellij", "idea"), ("intellij.ce", "idea"), ("PyCharm", "pycharm"),
                         ("pycharm.ce", "pycharm"), ("WebStorm", "webstorm"), ("CLion", "clion"), ("GoLand", "goland")] {
        let link = position.editorURL(for: file, bundleID: "com.jetbrains." + id)
        let query = link.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
        check(link?.scheme == scheme && link?.host == "open" && link?.fragment == nil
              && link?.absoluteString.contains("%2B") == true
              && query == [URLQueryItem(name: "file", value: file.path), URLQueryItem(name: "line", value: "12"),
                           URLQueryItem(name: "column", value: "7")], "JetBrains 文件名不能改变行列参数：\(id)")
    }
    for id in ["com.apple.TextEdit", "com.jetbrains.toolbox", "com.jetbrains.", "org.example.cursor", "com.microsoft.VSCode.evil"] {
        check(position.editorURL(for: file, bundleID: id) == nil, "未知应用沿用默认操作：\(id)")
    }
    for file in [URL(fileURLWithPath: "/tmp", isDirectory: true), URL(string: "https://example.org/test.swift")!,
                 URL(string: "file://server/remote.swift")!] {
        check(position.editorURL(for: file, bundleID: "com.microsoft.VSCode") == nil, "目录和非本机网址不使用代码跳转")
    }
}

private func testRelativePathLookup() {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    do {
        try fm.createDirectory(at: tmp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: tmp) }
        func file(_ path: String) throws -> URL {
            let url = tmp.appendingPathComponent(path, isDirectory: false)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
            return url
        }
        let source = try file("App/Sources/main.swift")
        _ = try file("App/Package.swift")
        let readme = try file("App/README.md")
        _ = try file("App/scripts/bundle.sh")
        let other = try file("Other/Sources/main.swift")
        guard let swift = SelectionRelativePath("Sources/main.swift:183:2"),
              let up = SelectionRelativePath("../README.md"),
              let shell = SelectionRelativePath("./scripts/bundle.sh") else {
            return check(false, "相对路径解析失败")
        }
        check(swift.path == "Sources/main.swift" && swift.location == ":183:2", "不把行号和列号当成文件名")
        let contextual = swift.contextualMatches(document: source.absoluteString)?.first
        check(contextual?.sourceLocation?.line == 183 && contextual?.sourceLocation?.column == 2,
              "项目根命中后应保留行列信息")
        let ranged = SelectionRelativePath("Sources/main.swift:4-35")?.indexedMatches([source.path, other.path], scope: tmp.path)
        check(ranged?.count == 2 && ranged?.allSatisfy { $0.sourceLocation?.line == 4 && $0.sourceLocation?.column == 1 } == true,
              "所有 Spotlight 候选都跳到范围首行")
        for path in ["App/scripts/bundle.sh", "App/Sources", "App/Image.png"] {
            if path.hasSuffix(".png") { _ = try file(path) }
            let result = SelectionActionResolver.detectLocalPath(in: tmp.appendingPathComponent(path).path + ":5")
            check(result != nil && result?.sourceLocation == nil, "脚本、目录、图片不使用编辑器跳转")
        }
        check(swift.contextualMatches(document: source.absoluteString)?.first?.url.lastPathComponent == "main.swift",
              "编辑器文档通过项目标记上溯到项目根")
        check(up.contextualMatches(document: source.path)?.first?.url.lastPathComponent == readme.lastPathComponent,
              "有起点时可以在项目内上溯")
        check(up.contextualMatches(document: nil) == [], "无起点时不能把上级路径交给全局搜索")
        check(up.contextualMatches(document: "https://example.org/main.swift") == [], "网页不能用作本机路径起点")
        check(shell.contextualMatches(document: readme.deletingLastPathComponent().absoluteString)?.first?.isExecutableOrBundle == true,
              "终端提供当前目录时应识别脚本并仅允许在访达定位")
        check(shell.contextualMatches(document: source.path) == [], "有起点时 ./ 不能偷换成项目根目录")
        check(SelectionRelativePath("../../Other/Sources/main.swift")?.contextualMatches(document: source.path) == [],
              "上溯不能越出项目根目录")
        let link = source.deletingLastPathComponent().appendingPathComponent("Link.swift")
        try fm.createSymbolicLink(at: link, withDestinationURL: other)
        check(SelectionRelativePath("./Link.swift")?.contextualMatches(document: source.path) == [],
              "不能通过项目中的链接打开外部文件")
        _ = try file("App/Sources/README.md")
        let alternatives = SelectionRelativePath("README.md")?.contextualMatches(document: source.path)
        check(alternatives?.count == 2, "工作目录与项目根各有同名文件时必须提供选择")
        check(SelectionRelativePath("Sources/")?.contextualMatches(document: readme.path)?.first?.isDirectory == true,
              "显式文件夹路径保留目录动作")
        check(SelectionRelativePath("Sources/main.swift/")?.contextualMatches(document: readme.path)?.isEmpty != false,
              "末尾有斜线的路径不能打开普通文件")
        let similar = try file("App/NotSources/main.swift")
        let hidden = try file(".Trash/Old/Sources/main.swift")
        let cache = try file("Library/Cache/Sources/main.swift")
        let indexed = [source, source, hidden, cache, similar, other].map(\.path)
        let matches = swift.indexedMatches(indexed, scope: tmp.path)
        check(matches.map(\.url.path) == [source.path, other.path], "按完整路径分量筛选，去掉重复、废纸篓、缓存及相似目录")
        let unique = swift.indexedMatches([source.path], scope: tmp.path)
        check(swift.canOpenIndexedMatch(unique, partial: false, hasDocument: false), "完整多级文件路径唯一命中时可打开")
        check(!swift.canOpenIndexedMatch(unique, partial: false, hasDocument: true), "已知目录未命中的文件须确认，防止误开其他项目")
        check(SelectionRelativePath("main.swift")?.canOpenIndexedMatch(unique, partial: false, hasDocument: false) == false,
              "索引仅匹配文件名时仍需确认")
        let directory = try file("App/en/vs/snipaste-mac/test.txt").deletingLastPathComponent()
        let another = try file("Other/en/vs/snipaste-mac/test.txt").deletingLastPathComponent()
        if let query = SelectionRelativePath("en/vs/snipaste-mac/") {
            let single = query.indexedMatches([directory.path], scope: tmp.path)
            let multiple = query.indexedMatches([directory.path, another.path], scope: tmp.path)
            for hasDocument in [true, false] {
                check(query.canOpenIndexedMatch(single, partial: false, hasDocument: hasDocument),
                      "唯一目录在终端和未提供工作目录的应用中都直接打开")
                check(!query.canOpenIndexedMatch(single, partial: true, hasDocument: hasDocument), "被截断的查询不能自动打开")
                check(!query.canOpenIndexedMatch(multiple, partial: false, hasDocument: hasDocument), "同名目录必须明确选择")
            }
        } else {
            check(false, "缺少对多级相对目录的支持")
        }
        check(swift.indexedMatches(indexed, scope: readme.deletingLastPathComponent().path).count == 1,
              "索引命中必须在查询目录内")
        check(swift.indexedMatches([source.path], scope: source.deletingLastPathComponent().path).isEmpty,
              "索引范围本身的目录名不能充当相对路径的首段")
        check(SelectionRelativePath("Sources/Link.swift")?.indexedMatches([link.path], scope: tmp.path) == [],
              "索引候选的链接不能跳出匹配项目")
        check(SelectionRelativePath("README.md")?.indexedMatches([tmp.path + "/App/../App/README.md"], scope: tmp.path) == [],
              "不信任索引中带上级分量的路径")
        check(up.indexedMatches([readme.path], scope: tmp.path).isEmpty, "带上级路径不能按后缀猜测")
        check(swift.indexedMatches([tmp.path + "/missing/Sources/main.swift"], scope: tmp.path).isEmpty, "忽略索引中过期的文件")
        check(swift.indexedMatches([source.path], scope: tmp.path).first?.isDirectory == false,
              "索引候选保留类型与重新校验所需的文件标识")
        let copies = try (0..<12).map { try file("Repo\($0)/Sources/main.swift").path }
        let crowded = swift.indexedMatches(copies + [source.path], scope: tmp.path)
        check(crowded.count == SelectionRelativePath.menuLimit + 1, "候选超出菜单上限时只多验证一条以便显示提示")
        check(swift.indexedMatches(Array((copies + [source.path]).reversed()), scope: tmp.path) == crowded,
              "索引返回顺序变化时同名候选顺序保持稳定")
        let prioritized = swift.indexedMatches(copies + [copies[9]], scope: tmp.path, preferredRoot: tmp.path + "/Repo9")
        check(prioritized.first?.url.path == copies[9] && prioritized.filter { $0.url.path == copies[9] }.count == 1,
              "上次确认的目录排到截断前并去重")
        check(swift.indexedMatches([other.path], scope: tmp.path, preferredRoot: tmp.path + "/App").first?.url.path == other.path,
              "记忆不能凭空增加未命中的候选")
    } catch {
        check(false, "无法创建相对路径用例")
    }
}

private func testSelectionFileTargets() {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    do {
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let folder = SelectionActionResolver.detectLocalPath(in: dir.path)
        check(folder?.isDirectory == true && folder?.isExecutableOrBundle == false, "普通目录仍可打开")
        let app = dir.appendingPathComponent("EmptyExample.app", isDirectory: true)
        let link = dir.appendingPathComponent("Shortcut", isDirectory: false)
        try fm.createDirectory(at: app, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: link, withDestinationURL: app)
        let hit = SelectionActionResolver.detectLocalPath(in: link.path)
        let actions = SelectionActionResolver.resolvedActions(for: link.path, configured: [.openPath], localPath: hit)
        check(actions == [.revealInFinder(URL(fileURLWithPath: link.path, isDirectory: true))],
              "无扩展名的链接指向应用包时只能在访达中定位")
        try fm.removeItem(at: app)
        check(SelectionActionResolver.detectLocalPath(in: link.path) == nil, "失效的链接不应提供文件动作")
        let image = dir.appendingPathComponent("Sample.png", isDirectory: false)
        try Data([1]).write(to: image)
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: image)
        guard let local = SelectionActionResolver.detectLocalPath(in: link.path) else {
            return check(false, "普通文件的符号链接应正常识别")
        }
        let open = SelectionResolvedAction.openFile(local.url, isDirectory: false)
        let pin = SelectionResolvedAction.pinImageFile(local.url)
        if case .openFile(let checked, false) = local.revalidated(open) {
            check(local.isImage && checked.lastPathComponent == "Sample.png"
                && checked.resolvingSymlinksInPath() == image.resolvingSymlinksInPath(),
                "普通图片链接在点击时应打开核对过的目标")
        } else {
            check(false, "有效的普通图片链接应保留打开动作")
        }
        try fm.moveItem(at: image, to: dir.appendingPathComponent("Old.png"))
        try Data([2]).write(to: image)
        check(local.revalidated(open) == .revealInFinder(local.url) && local.revalidated(pin) == .revealInFinder(local.url),
              "同名文件被替换后不再打开或读取")
        let plain = SelectionActionResolver.detectLocalPath(in: image.path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: image.path)
        check(plain?.revalidated(.openFile(image, isDirectory: false)) == .revealInFinder(image),
              "原文件被设为可执行时也要降级为访达定位")
        let executable = SelectionActionResolver.detectLocalPath(in: link.path)
        check(executable?.isExecutableOrBundle == true && executable?.isImage == false, "可执行文件伪装成图片也不能贴图")
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "EmptyExample.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: false)
        check(local.revalidated(open) == .revealInFinder(local.url), "点击前改指向应用包时降级为访达定位")
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "/dev")
        check(local.revalidated(open) == nil && SelectionActionResolver.detectLocalPath(in: link.path + "/null") == nil,
              "指向受限目录的链接和子路径应被拦截")
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "Shortcut")
        check(SelectionActionResolver.detectLocalPath(in: link.path) == nil, "循环链接应停止解析")
        for name in ["Test.command", "Test.webloc", "Test.inetloc", "Test.terminal"] {
            let item = dir.appendingPathComponent(name, isDirectory: false)
            try Data().write(to: item)
            try fm.removeItem(at: link)
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: name)
            check(SelectionActionResolver.detectLocalPath(in: link.path)?.isExecutableOrBundle == true,
                  "指向脚本或外部快捷方式的链接只在访达定位：\(name)")
        }
    } catch {
        check(false, "无法建立划词路径测试目录")
    }
}

private func testSelectionParagraphs() {
    func restore(_ raw: String, _ parts: [String]) -> String? {
        var pieces = parts.makeIterator()
        return SelectionGestureFilter.restoringParagraphs(in: raw) { pieces.next() }
    }
    let release = ["This release improves chat rendering.", "New", "• Plugins", "• Remote", "Fixed", "Fixed a bug."]
    let raw = release.joined()
    check(restore(raw, release) == release.joined(separator: "\n"), "网页正文、标题与列表分段，保留原有列表符号")
    check(restore(raw, [raw]) == nil, "行内链接、加粗和视觉软折行不产生新段落")
    check(restore("片段👨‍💻新版🇨🇳备注", ["片段👨‍💻", "新版🇨🇳", "备注"]) == "片段👨‍💻\n新版🇨🇳\n备注",
          "局部选区中的中文和 emoji 必须完整保留")
    check(restore("A\nB\r\nC\u{2028}DE", ["A", "\nB", "\r\n", "C\u{2028}", "D", "E"]) == "A\nB\r\nC\u{2028}D\nE",
          "已有换行、段落边界和显式 br 混排时只补缺少的换行")
    check(restore("A\r\nB", ["A\r", "\nB"]) == nil, "不能拆开 CRLF")
    check(restore("Title\tValue\nAlpha\tBeta", ["Title", "\tValue", "\nAlpha\t", "Beta"]) == nil,
          "Safari 表格已有制表符和换行时保持行列不变")
    check(restore("a  b c ", ["a ", " b", " c "]) == "a \n b\n c ", "保留每一段的首尾空格")
    check(restore("abc", ["a", "X", "c"]) == nil && restore("abc", ["a", ""]) == nil,
          "游标错位、停滞时丢弃全部已恢复的段落")
    check(restore("abc", ["a", "b"]) == nil && restore("abc", ["a", "bcd"]) == nil,
          "选区未覆盖完整或超出末尾时使用原文")
    check(restore("e\u{301}xy", ["é", "xy"]) == nil, "不能用 Unicode 规范等价掩盖码元差异")
    check(restore("\u{212B}xy", ["Å", "xy"]) == nil, "同长度的规范等价字符也必须逐码元匹配")
    let rows = (0..<40).map { "• 第 \($0) 项 👩🏽‍💻" }
    let restored = restore(rows.joined(), rows)
    check(restored == rows.joined(separator: "\n")
          && restored?.replacingOccurrences(of: "\n", with: "").utf16.elementsEqual(rows.joined().utf16) == true,
          "长列表只允许插入换行")
    var calls = 0
    let tooMany = SelectionGestureFilter.restoringParagraphs(in: String(repeating: "a", count: 65)) { calls += 1; return "a" }
    check(tooMany == nil && calls == 64, "超过段数上限时不得返回截断的列表")
    let tooLong = SelectionGestureFilter.restoringParagraphs(in: String(repeating: "a", count: 16_385)) { calls += 1; return "a" }
    check(tooLong == nil && calls == 64, "超长选区不进行段落查询")
}

private func testSelectionCopies() {
    for (previous, selection, expected) in [
        ("", "新段落", "新段落"),
        ("上段", "下段", "上段\n下段"),
        ("A\r\n", "B", "A\r\nB"),
        ("A", "\n  B", "A\n  B"),
        ("  A  ", "  B\n C ", "  A  \n  B\n C "),
        ("👩‍💻", "🖌️", "👩‍💻\n🖌️"),
    ] {
        check(TextTranslationPipeline.appendingSelection(selection, to: previous) == expected, "追加复制保留原文且不多加空行")
    }
    check(!TextTranslationPipeline.hasMultipleLines("\n Single line\r\n"), "单行前后的空白不显示合并选项")
    for separator in ["\n", "\r", "\r\n", "\u{2028}"] {
        let sample = ["中文", "断行", "", "A broken", "line."].joined(separator: separator)
        check(TextTranslationPipeline.hasMultipleLines(sample), "不同换行符均可触发合并")
        check(TextTranslationPipeline.mergeLineBreaks(sample) == "中文断行\n\nA broken line.", "合并断行保留段落、中英文接续与空格")
    }
    for separator in ["\n", "\r", "\r\n", "\u{0085}", "\u{2028}", "\u{2029}"] {
        let sample = ["第一句。", "  ", "", "第二段", "文本", "。"].joined(separator: separator)
        check(OCRTextFormatter.singleLineForCopy(sample) == "第一句。第二段文本。", "复制为一行须合并空行和句末断行")
    }
    for (source, expected) in [
        ("纯符号、空白、密码框及敏感应用的过滤仍然保留。\\\n\\\n验证全部通过，包括 31 组原生文本框。",
         "纯符号、空白、密码框及敏感应用的过滤仍然保留。验证全部通过，包括 31 组原生文本框。"),
        (" First.\n\nSecond para-\ngraph.\n- List item", "First. Second paragraph. - List item"),
        ("Key-\n\nvalue", "Key- value"),
        ("1-\nitem", "1- item"),
        ("-\nitem", "- item"),
        ("第一项\n- 下一项", "第一项 - 下一项"),
        ("C:\\work\\\n\\\nfile.txt", "C:\\work\\\\file.txt"),
        ("end\\\n\\", "end\\\\"),
        ("👩‍💻 is\n  here.", "👩‍💻 is here."),
        ("C:\\work\\\nfile.txt", "C:\\work\\file.txt"),
        ("A  B\\nC", "A  B\\nC"),
        ("  \r\n\t ", "")
    ] {
        check(OCRTextFormatter.singleLineForCopy(source) == expected, "复制为一行应保留原文中的有效字符：\(source)")
    }
}

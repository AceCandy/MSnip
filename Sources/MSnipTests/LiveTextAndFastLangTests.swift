import CoreGraphics
import Foundation
import MSnipCore

func testLiveTextLayoutAndFastLang() {
    // 1. LiveTextLine.buildCharEdges：正常字框、缺失插值、RTL 安全回退与光标定位
    let lineBox = CGRect(x: 0.1, y: 0.7, width: 0.4, height: 0.1)
    let edges = LiveTextLine.buildCharEdges(
        lineBox: lineBox,
        charBounds: [(0.10, 0.20), nil, (0.30, 0.40), (0.40, 0.50)]
    )
    check(edges.count == 5, "4 字符应产出 5 条单调边界")
    check(abs(edges[0] - 0.10) < 0.001 && abs(edges[4] - 0.50) < 0.001, "首尾边界贴合行框")
    check(abs(edges[1] - 0.20) < 0.001 && abs(edges[2] - 0.30) < 0.001, "缺失字符区间平滑插值")
    for i in 1..<edges.count { check(edges[i] >= edges[i - 1], "字符边界必须单调递增") }

    let rtlEdges = LiveTextLine.buildCharEdges(
        lineBox: lineBox,
        charBounds: [(0.40, 0.50), (0.30, 0.40), (0.20, 0.30), (0.10, 0.20)]
    )
    check(rtlEdges.count == 5 && rtlEdges[4] > rtlEdges[0], "RTL 倒序框安全回退均匀递增边界")

    let line = LiveTextLine(box: lineBox, text: "ABCD", charEdges: edges, rowIndex: 0)
    check(line.caretIndex(forUnitX: 0.05) == 0, "行左外侧吸附到 0")
    check(line.caretIndex(forUnitX: 0.12) == 0, "首字左半吸附到 0")
    check(line.caretIndex(forUnitX: 0.18) == 1, "首字右半吸附到 1")
    check(line.caretIndex(forUnitX: 0.48) == 4, "末字右半吸附到末尾")
    check(line.spanRect(from: 1, to: 3).width > 0.19, "spanRect 覆盖指定字符范围")

    // 2. LiveTextDocument：视觉行排序、命中测试、跨行拖选、反拖、双击选词、三击选行、链接与二维码提取
    let obs = [
        OCRLineObservation(box: CGRect(x: 0.1, y: 0.2, width: 0.7, height: 0.08), text: "联系 hi@msnip.online 或 https://msnip.online/docs。"),
        OCRLineObservation(box: CGRect(x: 0.55, y: 0.8, width: 0.35, height: 0.08), text: "世界"),
        OCRLineObservation(box: CGRect(x: 0.1, y: 0.8, width: 0.35, height: 0.08), text: "Hello_MSnip")
    ]
    let qr = DetectedBarcode(payload: "https://github.com/xy-tuoren/MSnip", box: CGRect(x: 0.8, y: 0.05, width: 0.15, height: 0.15), isQRCode: true)
    let doc = LiveTextDocument(observations: obs, barcodes: [qr])

    check(doc.lines.count == 3, "全部 3 段文字都保留")
    check(doc.lines[0].text == "Hello_MSnip" && doc.lines[1].text == "世界", "顶部视觉行按从左到右排列")
    check(doc.lines[0].rowIndex == doc.lines[1].rowIndex && doc.lines[2].rowIndex > doc.lines[0].rowIndex, "视觉行号正确分组")

    // 命中测试与缓冲带
    check(doc.hasInteractiveItem(atUnitPoint: CGPoint(x: 0.25, y: 0.84)), "文字中心精确命中")
    check(!doc.hasInteractiveItem(atUnitPoint: CGPoint(x: 0.5, y: 0.5)), "中间留白不误命中")
    check(doc.hasInteractiveItem(atUnitPoint: CGPoint(x: 0.88, y: 0.12)), "二维码热区命中")
    check(doc.hasInteractiveItem(atUnitPoint: CGPoint(x: 0.09, y: 0.84), padX: 0.02, padY: 0.02), "缓冲带内命中")

    // 同行拼接与跨行换行 + 反向拖选
    let multiSel = LiveTextSelection(
        anchor: LiveTextPosition(line: 2, char: 2),
        head: LiveTextPosition(line: 0, char: 6)
    )
    check(doc.selectedText(for: multiSel) == "MSnip世界\n联系", "反向跨行拖选应正确遵循中英拼接规则与异行换行")
    check(doc.selectionRects(for: multiSel).count == 3, "跨 3 段返回 3 个高亮矩形")

    let latinRowDoc = LiveTextDocument(observations: [
        OCRLineObservation(box: CGRect(x: 0.1, y: 0.8, width: 0.2, height: 0.08), text: "Hello"),
        OCRLineObservation(box: CGRect(x: 0.4, y: 0.8, width: 0.2, height: 0.08), text: "World")
    ])
    check(latinRowDoc.selectAll().map { latinRowDoc.selectedText(for: $0) } == "Hello World", "同行英文段之间自动补单个空格")

    // 双击选词与三击选行与全选
    let wordSel = doc.wordSelection(at: LiveTextPosition(line: 0, char: 3))
    check(wordSel.map { doc.selectedText(for: $0) } == "Hello_MSnip", "双击英文标识符选中整词")
    let cjkSel = doc.wordSelection(at: LiveTextPosition(line: 1, char: 0))
    check(cjkSel.map { doc.selectedText(for: $0) } == "世界", "双击中文词段选中连续中文")
    let lineSel = doc.lineSelection(atLine: 0)
    check(lineSel.map { doc.selectedText(for: $0) } == "Hello_MSnip", "三击选中整行")
    check(doc.selectAll().map { doc.selectedText(for: $0) }?.contains("hi@msnip.online") == true, "全选覆盖末行")

    // 拖出上沿/下沿顺滑吸附首尾
    check(doc.nearestPosition(forUnitPoint: CGPoint(x: 0.5, y: 0.99)) == LiveTextPosition(line: 0, char: 0), "拖到顶外吸附到首字符")
    check(doc.nearestPosition(forUnitPoint: CGPoint(x: 0.5, y: 0.01)) == LiveTextPosition(line: 2, char: doc.lines[2].charCount), "拖到底外吸附到末字符")

    // 内联链接与二维码提取（自动剥离尾部句号）
    let urls = doc.links.filter { $0.kind == .url }
    let emails = doc.links.filter { $0.kind == .email }
    let bcs = doc.links.filter { $0.kind == .barcode }
    check(urls.first?.value == "https://msnip.online/docs" && urls.first?.openURL?.absoluteString == "https://msnip.online/docs", "内联 URL 正确剥离尾部标点")
    check(emails.first?.value == "hi@msnip.online" && emails.first?.openURL?.absoluteString == "mailto:hi@msnip.online", "内联邮箱正确生成 mailto 链接")
    check(bcs.first?.openURL?.absoluteString == "https://github.com/xy-tuoren/MSnip", "二维码网址可直接打开")

    // 3. P2 轻量语种快速判定（日常中/英/日/韩与代码零 NLLanguageRecognizer，欧语/重音安全交回 NL）
    check(TranslationTargetLang.fastDetectLanguage("今天待机内存降到了 25 MB") == "zh-Hans", "简体中文快速命中 zh-Hans")
    check(TranslationTargetLang.fastDetectLanguage("這是繁體中文記憶體設定視窗測試") == "zh-Hant", "繁体中文快速命中 zh-Hant")
    check(TranslationTargetLang.fastDetectLanguage("Hello world, this is a fast memory test.") == "en", "英文句子快速命中 en")
    check(TranslationTargetLang.fastDetectLanguage("LiveTextImageView.applyDocument()") == "en", "驼峰代码片段快速命中 en")
    check(TranslationTargetLang.fastDetectLanguage("こんにちは、世界") == "ja", "日文假名快速命中 ja")
    check(TranslationTargetLang.fastDetectLanguage("안녕하세요 반갑습니다") == "ko", "韩文谚文快速命中 ko")
    check(TranslationTargetLang.fastDetectLanguage("bonjour comment allez vous") == nil, "法语交回 NLLanguageRecognizer")
    check(TranslationTargetLang.fastDetectLanguage("Guten Morgen, wie geht es dir") == nil, "德语交回 NLLanguageRecognizer")
    check(TranslationTargetLang.fastDetectLanguage("hola gracias por todo") == nil, "西语交回 NLLanguageRecognizer")
    check(TranslationTargetLang.fastDetectLanguage("überraschung résumé") == nil, "带重音拉丁文交回 NLLanguageRecognizer")
    check(TranslationTargetLang.fastDetectLanguage("Привет мир") == nil, "西里尔文交回 NLLanguageRecognizer")
    check(TranslationTargetLang.fastDetectLanguage("foobar") == nil, "无特征纯 ASCII 单词交回 NLLanguageRecognizer")

    // 4. Issue #57：第三方输入法候选窗层级避让策略（仅标记文字框 + 非 com.apple. 输入源生效，数字框与系统输入法零受影响）
    check(!IMEWindowLevelPolicy.isThirdPartyInputSource(id: nil), "空输入源 ID 视为非第三方")
    check(!IMEWindowLevelPolicy.isThirdPartyInputSource(id: "com.apple.keylayout.ABC"), "苹果 ABC 键盘不触发降层级")
    check(!IMEWindowLevelPolicy.isThirdPartyInputSource(id: "com.apple.inputmethod.SCIM.ITABC"), "苹果简体拼音不触发降层级")
    check(!IMEWindowLevelPolicy.isThirdPartyInputSource(id: "com.apple.inputmethod.TCIM.Zhuyin"), "苹果繁体注音不触发降层级")
    check(IMEWindowLevelPolicy.isThirdPartyInputSource(id: "org.openvanilla.inputmethod.OpenVanilla"), "OpenVanilla 识别为第三方输入法")
    check(IMEWindowLevelPolicy.isThirdPartyInputSource(id: "im.rime.inputmethod.Squirrel.Hans"), "鼠须管 Rime 识别为第三方输入法")
    check(IMEWindowLevelPolicy.isThirdPartyInputSource(id: "com.tencent.inputmethod.wetype"), "微信输入法识别为第三方输入法")

    let shield = 2_147_483_628
    check(IMEWindowLevelPolicy.effectiveWindowLevel(baseLevel: shield, editingIMEField: true, thirdPartyIME: true) == 100,
          "编辑标记文字框 + 第三方输入法时覆盖层降到 100")
    check(IMEWindowLevelPolicy.effectiveWindowLevel(baseLevel: 1000, editingIMEField: true, thirdPartyIME: true) == 100,
          "录屏画板编辑标记文字框 + 第三方输入法时降到 100")
    check(IMEWindowLevelPolicy.effectiveWindowLevel(baseLevel: shield, editingIMEField: true, thirdPartyIME: false) == shield,
          "使用苹果自带输入法时保持原层级不变")
    check(IMEWindowLevelPolicy.effectiveWindowLevel(baseLevel: shield, editingIMEField: false, thirdPartyIME: true) == shield,
          "编辑圆角百分比等非标记数字框时即使第三方输入法也不降层级")
    check(IMEWindowLevelPolicy.effectiveWindowLevel(baseLevel: 3, editingIMEField: true, thirdPartyIME: true) == 3,
          "原本低于 100 的普通悬浮窗不抬高")

    // 5. Issue #55：翻译并原地替换独立目标语言（默认跟随、独立配置、自定义语言、旧配置兼容与 nil 不落盘）
    let defCfg = TranslationSettingsConfig(targetLang: .zhHans)
    check(defCfg.replaceTargetLang == nil && defCfg.effectiveReplaceTargetLang == .zhHans,
          "未单独设置原地替换语种时应跟随默认目标语言")
    if let encoded = try? JSONEncoder().encode(defCfg),
       let jsonStr = String(data: encoded, encoding: .utf8) {
        check(!jsonStr.contains("replaceTargetLang"), "跟随默认目标语言时 JSON 不写出 replaceTargetLang 键")
    } else {
        check(false, "默认配置编码失败")
    }
    let splitCfg = TranslationSettingsConfig(targetLang: .zhHans, replaceTargetLang: .en)
    check(splitCfg.effectiveReplaceTargetLang == .en, "单独设置原地替换语种后应生效")
    if let data = try? JSONEncoder().encode(splitCfg),
       let decoded = try? JSONDecoder().decode(TranslationSettingsConfig.self, from: data) {
        check(decoded.targetLang == .zhHans && decoded.replaceTargetLang == .en && decoded.effectiveReplaceTargetLang == .en,
              "独立原地替换语种往返编解码一致")
    } else {
        check(false, "独立原地替换语种编解码失败")
    }
    let customReplace = TranslationSettingsConfig(targetLang: .zhHans, replaceTargetLang: TranslationTargetLang(rawValue: "custom:地道商务英文"))
    if let data = try? JSONEncoder().encode(customReplace),
       let decoded = try? JSONDecoder().decode(TranslationSettingsConfig.self, from: data) {
        check(decoded.effectiveReplaceTargetLang.customText == "地道商务英文", "原地替换支持自定义目标语言往返")
    } else {
        check(false, "自定义原地替换语种编解码失败")
    }
    let legacyJSON = Data(#"{"targetLang":"ja","autoMergeLineBreaks":true}"#.utf8)
    if let decodedLegacy = try? JSONDecoder().decode(TranslationSettingsConfig.self, from: legacyJSON) {
        check(decodedLegacy.targetLang == .ja && decodedLegacy.replaceTargetLang == nil && decodedLegacy.effectiveReplaceTargetLang == .ja,
              "缺少 replaceTargetLang 键的旧配置文件平滑回退跟随默认")
    } else {
        check(false, "旧配置解码失败")
    }

    // 6. 按上次译文反译：配置往返、永不透传哨兵值、语种归一化、短词过滤、同应用隔离、同语种保护、活跃续期与超时淘汰
    let revCfg = TranslationSettingsConfig(targetLang: .autoZhEn, replaceTargetLang: .reverseLastSource)
    check(revCfg.usesReverseLastSourceForReplace, "选中按上次译文反译时开关标志为真")
    check(revCfg.effectiveReplaceTargetLang == .autoZhEn && !revCfg.effectiveReplaceTargetLang.isReverseLastSource,
          "无记忆回退时 effectiveReplaceTargetLang 必须回退到 targetLang，绝不透传哨兵 rawValue")
    check(TranslationTargetLang.reverseLastSource.displayName == "按上次译文反译", "按上次译文反译文案正确")
    if let data = try? JSONEncoder().encode(revCfg),
       let decoded = try? JSONDecoder().decode(TranslationSettingsConfig.self, from: data) {
        check(decoded.replaceTargetLang == .reverseLastSource && decoded.usesReverseLastSourceForReplace,
              "按上次译文反译往返编解码一致")
    } else {
        check(false, "按上次译文反译编解码失败")
    }

    check(ReplaceReverseLanguageMemory.normalizedTargetLang(from: "ja") == .ja, "ja 归一化")
    check(ReplaceReverseLanguageMemory.normalizedTargetLang(from: "en-US") == .en, "en-US 归一化为 en")
    check(ReplaceReverseLanguageMemory.normalizedTargetLang(from: "zh-TW") == .zhHant, "zh-TW 归一化为 zh-Hant")
    check(ReplaceReverseLanguageMemory.normalizedTargetLang(from: "zh-CN") == .zhHans, "zh-CN 归一化为 zh-Hans")
    check(ReplaceReverseLanguageMemory.normalizedTargetLang(from: "fr-FR") == .fr, "fr-FR 归一化为 fr")
    check(ReplaceReverseLanguageMemory.normalizedTargetLang(from: "auto") == nil, "auto 不应记入反译记忆")
    check(ReplaceReverseLanguageMemory.normalizedTargetLang(from: "und") == nil, "und 不应记入反译记忆")
    check(ReplaceReverseLanguageMemory.normalizedTargetLang(from: "reverse_last_source") == nil, "哨兵值不应记入反译记忆")

    check(ReplaceReverseLanguageMemory.nlDetectionConfidenceThreshold(for: "git") == nil, "极短 ASCII 词过滤不入 NL")
    check(ReplaceReverseLanguageMemory.nlDetectionConfidenceThreshold(for: "PR") == nil, "极短缩写词过滤不入 NL")
    check(ReplaceReverseLanguageMemory.nlDetectionConfidenceThreshold(for: "Bonjour") == 0.85, "足够长的纯 ASCII 文本走 0.85 门槛")
    check(ReplaceReverseLanguageMemory.nlDetectionConfidenceThreshold(for: "café") == 0.80, "带重音拉丁词走 0.80 门槛")
    check(ReplaceReverseLanguageMemory.nlDetectionConfidenceThreshold(for: "нет") == 0.80, "西里尔短词走 0.80 门槛")

    check(ReplaceReverseLanguageMemory.defaultTTL == 30 * 60, "按上次译文反译默认有效期应为 30 分钟")
    var mem = ReplaceReverseLanguageMemory(ttl: 900)
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    mem.record(appKey: "com.tinyspeck.slackmacgap", detectedSourceCode: "ja", now: t0)

    // 关闭反译模式时忽略记忆
    let rOff = mem.resolveReplaceTarget(settings: splitCfg, appKey: "com.tinyspeck.slackmacgap", draftLangCode: "zh-Hans", now: t0.addingTimeInterval(60))
    check(rOff.target == .en && !rOff.reversedFromMemory, "未开启反译模式时始终按固定目标语言")

    // 同应用内写中文 → 反译成日语
    let rHit = mem.resolveReplaceTarget(settings: revCfg, appKey: "com.tinyspeck.slackmacgap", draftLangCode: "zh-Hans", now: t0.addingTimeInterval(60))
    check(rHit.target == .ja && rHit.reversedFromMemory, "同应用内刚译过日语，写中文应反译为日语")

    // 跨应用完全隔离
    let rOther = mem.resolveReplaceTarget(settings: revCfg, appKey: "com.tencent.xinWeChat", draftLangCode: "zh-Hans", now: t0.addingTimeInterval(65))
    check(rOther.target == .autoZhEn && !rOther.reversedFromMemory, "切换到其他应用不应串台")

    // 草稿与记忆同语种时自动回退，避免日→日 / 中→中无效替换
    let rSame = mem.resolveReplaceTarget(settings: revCfg, appKey: "com.tinyspeck.slackmacgap", draftLangCode: "ja", now: t0.addingTimeInterval(70))
    check(rSame.target == .autoZhEn && !rSame.reversedFromMemory, "草稿与记忆同语种时应平滑回退默认目标语言")

    // 活跃对话在 10 分钟后命中并续期，到 20 分钟仍有效；静置超过 15 分钟后过期
    let rKeepAlive = mem.resolveReplaceTarget(settings: revCfg, appKey: "com.tinyspeck.slackmacgap", draftLangCode: "zh-Hans", now: t0.addingTimeInterval(600))
    check(rKeepAlive.target == .ja && rKeepAlive.reversedFromMemory, "10 分钟内命中应成功并续期")
    let rExtended = mem.resolveReplaceTarget(settings: revCfg, appKey: "com.tinyspeck.slackmacgap", draftLangCode: nil, now: t0.addingTimeInterval(1200))
    check(rExtended.target == .ja && rExtended.reversedFromMemory, "续期后 20 分钟仍在活跃窗口内且草稿语种未知时允许反译")
    let rExpired = mem.resolveReplaceTarget(settings: revCfg, appKey: "com.tinyspeck.slackmacgap", draftLangCode: "zh-Hans", now: t0.addingTimeInterval(1200 + 901))
    check(rExpired.target == .autoZhEn && !rExpired.reversedFromMemory, "静置超过 TTL 后应失效并回退默认")

    // 超过 maxApps 容量上限时淘汰最早记录
    var capMem = ReplaceReverseLanguageMemory(ttl: 900)
    for i in 0..<20 {
        capMem.record(appKey: "app.\(i)", detectedSourceCode: "fr", now: t0.addingTimeInterval(Double(i)))
    }
    let evicted = capMem.resolveReplaceTarget(settings: revCfg, appKey: "app.0", draftLangCode: "zh-Hans", now: t0.addingTimeInterval(30))
    let kept = capMem.resolveReplaceTarget(settings: revCfg, appKey: "app.19", draftLangCode: "zh-Hans", now: t0.addingTimeInterval(30))
    check(!evicted.reversedFromMemory && kept.target == .fr && kept.reversedFromMemory, "超出应用上限时应淘汰最早记录并保留最新记录")
}

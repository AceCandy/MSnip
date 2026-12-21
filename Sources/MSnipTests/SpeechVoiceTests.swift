import MSnipCore

func testSpeechVoiceSelection() {
    check(SpeechVoiceSelector.resultLanguage(for: .zhHans, mode: .polish) == nil,
          "润色不能沿用翻译时选中的目标语言")
    check(SpeechVoiceSelector.resultLanguage(for: .autoZhEn, mode: .translate) == nil
          && SpeechVoiceSelector.resultLanguage(for: .custom("口语风格"), mode: .translate) == nil,
          "自动互译和自定义风格按实际文本选音")
    check(SpeechVoiceSelector.resultLanguage(for: .language("yue"), mode: .translate) == "yue"
          && SpeechVoiceSelector.resultLanguage(for: .custom("粤语口语"), mode: .translate) == "yue",
          "内置与自定义粤语都保留粤语朗读提示")
    for style in ["粵語口語", "廣東話", "Conversational Cantonese"] {
        check(SpeechVoiceSelector.resultLanguage(for: .custom(style), mode: .translate) == "yue",
              "繁体和英文的粤语描述应当保留粤语朗读提示")
    }
    // 支持系统按语言保存的交替数组和字典。
    let axArrayPref: [Any] = [
        "en", ["_type": "Speech.VoiceSelection", "voiceId": "com.apple.voice.premium.en-GB.Daniel"],
        "zh-Hans", ["_type": "Speech.VoiceSelection", "voiceId": "com.apple.siri.natural.zh-CN-D"]
    ]
    check(SpeechVoiceSelector.preferredVoiceIdentifier(for: "en-US", from: axArrayPref) == "com.apple.voice.premium.en-GB.Daniel",
          "辅助功能交替数组中的 en 偏好应匹配 en-US")
    check(SpeechVoiceSelector.preferredVoiceIdentifier(for: "zh-CN", from: axArrayPref) == "com.apple.siri.natural.zh-CN-D",
          "辅助功能中的 zh-Hans 偏好应匹配 zh-CN")
    check(SpeechVoiceSelector.preferredVoiceIdentifier(for: "zh-TW", from: axArrayPref) == nil,
          "简体中文偏好不应串台匹配到繁体 zh-TW")
    check(SpeechVoiceSelector.preferredVoiceIdentifier(for: "ja-JP", from: ["ja-JP": "com.apple.voice.enhanced.ja-JP.Kyoko"]) == "com.apple.voice.enhanced.ja-JP.Kyoko",
          "字典格式的辅助功能偏好也应正常解析")
    func preferred(_ language: String, _ entries: [String: String]) -> String? {
        SpeechVoiceSelector.preferredVoiceIdentifier(for: language, from: entries)
    }
    check(preferred("zh-CN", ["zh_Hans_CN": "cn"]) == "cn", "完整的简体中文语言标记应命中")
    check(preferred("zh-TW", ["zh-Hant-TW": "tw", "zh-Hant-HK": "hk"]) == "tw", "完整的繁体中文语言标记应保留地区")
    check(preferred("en-US", ["en_GB": "gb"]) == "gb", "只为英语指定了一种地区音色时应当沿用")
    check(preferred("en-US", ["en-GB": "gb", "en-AU": "au"]) == nil, "不能按字典遍历顺序挑选多个其他地区的偏好")
    check(preferred("en-US", ["en": "en", "EN_us": "us", "en-GB": "gb"]) == "us", "相同地区的偏好优先")
    check(preferred("en-US", ["en": "en", "en-GB": "gb"]) == "en", "通用偏好优先于其他地区")
    check(preferred("zh-HK", ["zh-Hant": "tw", "yue_HK": "hk"]) == "hk", "香港粤语匹配新系统的 yue-HK")
    check(preferred("yue-HK", ["zh_Hant_HK": "hk"]) == "hk", "粤语兼容旧系统的香港标记")
    check(preferred("zh-HK", ["zh-Hant": "tw"]) == nil, "不能将普通繁中偏好当成粤语")
    check(preferred("zh-CN", ["zh-TW": "tw", "zh-HK": "hk"]) == nil, "简中不能借用繁中或粤语的地区偏好")
    check(preferred("zh-TW", ["zh-Hans-CN": "cn", "yue": "hk"]) == nil, "繁中不能借用简中或粤语的地区偏好")
    check(preferred("zh-SG", ["zh-SG": "sg", "zh-CN": "cn"]) == "sg", "优先同地区的中文音色")
    check(preferred("no", ["nb-NO": "nora"]) == "nora", "挪威语沿用系统书面挪威语声音")
    check(SpeechVoiceSelector.preferredVoiceIdentifiers(for: "en-US", from: ["en-US": "old", "en": "new"]) == ["old", "new"],
          "地区偏好被移除时，仍可尝试通用偏好")
    check(preferred("en-US", ["en_US": "  ", "en-GB": " gb "]) == "gb", "忽略空白音色编号")
    check(SpeechVoiceSelector.isLanguageCompatible("yue-HK", for: "zh-HK")
          && SpeechVoiceSelector.isLanguageCompatible("zh-Hant-HK", for: "yue"), "粤语新旧标记互通")
    check(!SpeechVoiceSelector.isLanguageCompatible("zh-TW", for: "zh-HK")
          && !SpeechVoiceSelector.isLanguageCompatible("yue-HK", for: "zh-CN"), "粤语与普通话不能互相替代")

    let voices: [SpeechVoiceCandidate] = [
        .init(identifier: "tw", language: "zh-TW", quality: 3),
        .init(identifier: "hk", language: "yue-HK", quality: 1)
    ]
    check(SpeechVoiceSelector.bestVoiceIdentifier(for: "zh-HK", candidates: voices) == "hk",
          "粤语必须优先于质量更高的台湾普通话")
    check(SpeechVoiceSelector.bestVoiceIdentifier(for: "yue", candidates: [voices[0]]) == nil,
          "没有粤语音色时不应读成普通话")
    check(SpeechVoiceSelector.bestVoiceIdentifier(for: "zh-TW", candidates: voices, preferredID: "hk") == "tw",
          "偏好中的错误语言不能覆盖当前朗读语言")

    let sampleVoices: [SpeechVoiceCandidate] = [
        .init(identifier: "com.apple.voice.super-compact.en-US.Samantha", language: "en-US", quality: 1),
        .init(identifier: "com.apple.eloquence.en-US.Eddy", language: "en-US", quality: 2),
        .init(identifier: "com.apple.speech.synthesis.voice.Fred", language: "en-US", quality: 3),
        .init(identifier: "com.apple.voice.novelty.en-US.Bells", language: "en-US", quality: 3, isNovelty: true),
        .init(identifier: "com.apple.siri.natural.en-US-G", language: "en-US", quality: 2),
        .init(identifier: "com.apple.ttsbundle.gryphon-neural_Simone_en-US_premium", language: "en-US", quality: 2),
        .init(identifier: "com.apple.voice.premium.en-GB.Daniel", language: "en-GB", quality: 3),
        .init(identifier: "com.apple.voice.compact.zh-CN.Tingting", language: "zh-CN", quality: 1),
        .init(identifier: "com.apple.siri.natural.Li-Mu", language: "zh-CN", quality: 2),
        .init(identifier: "com.apple.ttsbundle.gryphon-neural_Chenghan_zh-TW_premium", language: "zh-TW", quality: 2)
    ]
    check(SpeechVoiceSelector.bestVoiceIdentifier(for: "en-US", candidates: sampleVoices) == "com.apple.ttsbundle.gryphon-neural_Simone_en-US_premium",
          "系统没有返回可用音色时，en-US 应优先选同地区最高质量神经网络音色并跳过新奇/Eloquence/MacinTalk")
    check(SpeechVoiceSelector.bestVoiceIdentifier(for: "en-US", candidates: sampleVoices, preferredID: "com.apple.voice.premium.en-GB.Daniel") == "com.apple.voice.premium.en-GB.Daniel",
          "用户在辅助功能中为英文指定英式音色时应优先尊重系统偏好")
    check(SpeechVoiceSelector.bestVoiceIdentifier(for: "en-US", candidates: sampleVoices, preferredID: "com.apple.siri.natural.Li-Mu") == "com.apple.ttsbundle.gryphon-neural_Simone_en-US_premium",
          "跨语种不兼容偏好（中文音色读英文）应被安全忽略并回退到英文最优音色")
    check(SpeechVoiceSelector.bestVoiceIdentifier(for: "zh-CN", candidates: sampleVoices) == "com.apple.siri.natural.Li-Mu",
          "zh-CN 应优先选用同地区 Siri 自然音色而非紧凑机械音或台湾腔")
    let compactOnly: [SpeechVoiceCandidate] = [
        .init(identifier: "com.apple.voice.super-compact.zh-CN.Tingting", language: "zh-CN", quality: 1),
        .init(identifier: "com.apple.voice.compact.zh-CN.Tingting", language: "zh-CN", quality: 1)
    ]
    check(SpeechVoiceSelector.bestVoiceIdentifier(for: "zh-CN", candidates: compactOnly) == "com.apple.voice.compact.zh-CN.Tingting",
          "同为默认质量时应优先 compact 而非 super-compact")
}

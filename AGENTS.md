# MSnip 开发指南 (AGENTS.md)

## 1. 项目概览
- **名称**：`MSnip`（麦截）
- **定位**：轻量纯原生 macOS 截图、圈记、贴图、滚动长截图、GIF/MP4 录屏、离线 OCR / LaTeX 识别与多引擎原位/流式翻译工具（零第三方依赖）。
- **兼容性目标**：`macOS 14.0+`（Sonoma 及以上），Apple 芯片（`arm64`）与 Intel（`x86_64`）分别出包，不再打 Universal；不要再为 macOS 14 以下写 `#available` 回退分支。

## 2. 架构与目录规范
- `Sources/MSnipCore/`：数据模型、核心几何、像素渲染与媒体算法库（不依赖窗口与全局状态，100% 可单测）：
  - `GeometryAndSampling.swift` / `VisualDetector.swift` / `VisualPanelDetector.swift`：几何计算、八向控制柄、像素卡尺、安全采样器、四边闭合视觉边缘探测与窄高面板（侧栏、按钮栏）的长边探测。
  - `ImageTransform.swift`：无损旋转 / 翻转 / 裁切与多张贴图的边缘磁吸对齐（保留原图色彩空间）。
  - `Annotation.swift` / `Document.swift`：12 种工具模型、控制柄、分段橡皮擦与 100 步 CoW 快照撤销/重做栈。
  - `AnnotationRenderer.swift` / `BackdropBeautifier.swift` / `ImageCollageStitcher.swift`：`CGContext` + `Accelerate/vImage` SIMD 高清渲染、衬底美化与多图拼接（导出缩放 `CollageExportSizing` 由导出和预览共用，所见即所得）。
  - `ScrollFrameDigest.swift` / `ScrollStitcher.swift` / `ScrollOverlapVerifier.swift` / `ScrollRevisitIndex.swift`：抗侧边栏/Sticky 栏的滚动长图拼接与失步自愈状态机；回看已截内容时按逐行特征认出位置，不重复拼接（只在按上一帧位置预测的落点附近找，重复的列表和表格不会被误认成回看而停止拼接）；跟丢后按相邻帧位移推算位置、记下跟丢前的方向，往上滚过开始截图的位置时不会把那里的内容接到末尾；跟丢的那一帧与最新帧之间只隔着一片空白时（留白多的页面快滚），只在「重叠部分两边都没有文字」的位移里按前后帧速度估一个接上，估计超出可重叠范围才当作滚过了整屏首尾相接（空白长度可能差几像素，不会重复或丢内容）；拼接时逐行去掉右缘浮层滚动条的滑块。
  - `ScrollBidirectionalStitcher.swift`：双向长截图。开始位置往下由正向拼接器接在末尾，往上由反向拼接器（`reversed`，每帧上下翻转后拼）接在开头，两边共用同一套对齐与固定栏处理，结束时在开始那一帧处对接（固定顶栏只留一份）；每帧由视口所在一侧拼接，另一侧只同步位置，折返越过起点时换边（快滚时用首帧核验落点）。还负责实时预览：长图按固定宽度渲染、只取当前画面附近的一段，并给出当前画面在长图里的位置（预览里的定位框）。改动拼接逻辑后跑 `ScrollRealWorldTests`（整页按真实滚动轨迹切帧，结果须逐像素一致；含 1x 屏终端输出与先往上再往下的双向轨迹）。
  - `MediaClipEncoder.swift` / `SparseGIF.swift` / `RecordingOverlayCompositor.swift` / `MP4FramePipeline.swift`：LZ4 磁盘流式暂存 GIF 与硬件 H.264 MP4 编码器及点击波纹/按键 HUD 合成；长 GIF 逐帧取色，少色不透明画面优先只写变化矩形；MP4 同尺寸帧只复制一次，直接在编码缓冲上画叠加层。
  - `OCRImagePreprocessor.swift` / `OCRTextFormatter.swift` / `OCRLatexModels.swift`：OCR 图像预处理（小图放大、补同色留白；不放大的竖长图只补上下，左右留白会让 Vision 漏掉一半以上的行；长宽比超过 6 的长图由 `OCRStripPlanner` 切成重叠的段分别识别，整张交给 Vision 超过约 8 倍会一个字都认不出）、排版/表格重组、一键隐码的敏感字段识别（增强图与原图各识字一遍取并集，容忍 @ 被认成 0 等，同一邮箱一处认对处处遮住）与多引擎 OCR/LaTeX 模型配置。
  - `TranslationModels.swift` / `TranslationConfigStore.swift` / `LLMProtocolHelpers.swift` / `TextTranslationPipeline.swift`：多协议翻译配置（每个服务记住上次拉到的模型列表及当时的接口地址，接口地址变了就不再给出）、`0600` 本地隔离与可选系统钥匙串（`Security`）加密凭据仓；文本翻译的断行合并、敏感应用过滤、借剪贴板复制 / 粘贴时能否合成按键的判定（`SelectionGestureFilter.clipboardCommandPlan`）、系统词典解析与内存翻译历史。
  - `ClipboardImagePromise.swift` / `CaptureHistoryRing.swift` / `ColorSampling.swift` / `ShortcutModels.swift`：延迟剪贴板提供器、异步微缩略图环形历史与取色/快捷键模型。
  - `SmartClipboardProjectionManager.swift` / `EditorPasteMonitor.swift`：终端、编辑器与访达粘贴适配（终端里贴出临时 PNG 路径、访达里贴文件、普通应用贴图片；编辑器里只在必要时短暂监听内置终端焦点）。
  - `CommandAndShelfModels.swift` / `HotKeyConflictModels.swift` / `ImageExportOptions.swift` / `TextPinCardRenderer.swift`：识字呈现方式（自动 / 静默直拷 / 双栏面板；`OCRDefaultPresentation.decide` 按图的大小决定，所有识字入口经 `AppController.presentOCR` 统一执行，⌥ 换成另一种；自动选了静默时识别出超过 15 行或表格仍打开双栏核对）与暂存架模型、热键冲突模型、外观与导出选项、剪贴板文字转便签贴图。
  - `VisionWorkerProtocol.swift`：识字子进程的管道协议（请求头、原始 RGBA 像素与识别结果的二进制编解码，不落临时文件），以及模型准备记录与读结果的等待上限。
  - `DiagnosticLog.swift`：`MSnipLog` 本地诊断日志（系统统一日志 + `~/Library/Logs/MSnip` 双文件滚动、写盘前统一脱敏）。
  - `AutoSnapPolicy.swift`：截图自动吸附的取舍规则（同窗移动时快表只预热候选，精查确认后直接换框，经过控件缝隙时短暂保留原框，单击按落点独立确认，已校验缓存按探测点纠错并淘汰最早的），保证高亮框不会「变了又跳回」。`AutoSnapStickyTrail` 记住同一窗口里显示过、仍包含光标的框：探测结果随探测点变化（同一分组里挪几点，可能这次认出分组、下次只认出整个窗口），所以光标还在当前框里时只接受更小的子框，离开后退回仍包含光标的上一层；跨窗口或手动切层时重置，单击选中也走同一规则。
  - `TranslationPatchLayout.swift`：原位翻译译文底色块排版（译文按原字号放不下时先向右、再向下扩进原图上的纯底色空白处，不压住其他段落与内容；底色块完全不透明，原文不会透出残影）。
  - `RowLabelMatcher.swift`：设置页「行标签 → 控件」配对（开关、下拉、滑块、输入框本身没有文字，旁白靠同一行左侧的说明文字读出名称）。
  - `UpdateCheck.swift`：检查更新的版本号比较、GitHub `releases/latest` 解析（只认本仓库发布页链接，过滤草稿与预发布）与每天一次的检查间隔。
  - `Localization.swift`：`L()` 界面文案本地化（中文原文作键、只认 `%@` 占位符的防崩溃格式化；界面语言解析为简体 / 繁体 / 英文 `MSnipL10n.Language`；繁体在运行时转换：键有整条译文就用它，否则按 `Phrases.strings` 的词组规则从左到右取最长片段替换，其余部分用 ICU「Hans-Hant」逐字转换，结果按键缓存；语种名（`chineseForDisplay`）也走这套转换）与界面语言偏好 `MSnipInterfaceLanguage`。
- `Sources/MSnip/`：macOS AppKit 平台接入层：
  - `App/`：菜单栏 `NSStatusItem`、应用主控制器生命周期、快存与各子会话路由；`AppOCRRouting.swift` 是识字的统一出口（静默识字时提示一直显示到出结果，两秒后带上已等待秒数，可点「改看双栏」放弃静默改开双栏）。
  - `Config/`：本地 JSON 偏好配置、导出导入/诊断报告与开机自启封装（`SMAppService` / `LaunchAgents`）。
  - `Capture/`：`ScreenCaptureKit` 缓存过滤器抓屏、独立窗口透明阴影截图、`SCStream` 局部流采样与三层区域探测器。还没有录屏授权记录时不调用 ScreenCaptureKit（`ScreenCapturer.hasTCCRecord`，按代码签名 CDHash 记录）：第一次调用会立刻弹出系统授权框，和自己的提示、拖动引导同时出现；授权只走权限引导，用户从引导卡片拖入列表后才用它实时确认是否生效。引导在确认真的缺少权限后，先用 `tccutil reset` 清掉旧记录再打开系统设置（不论签名方式：ad-hoc 包升级后、或本机证书包遇到同一台 Mac 上 ad-hoc 包留下的、绑定旧 CDHash 的记录，都会出现「开关开着却不生效、怎么拨都加不上」）。
  - `Overlay/`：全屏冻结覆盖层窗口、自动吸附平滑过渡（设置里可关闭，`autoSnapEnabled`；截图中按「开 / 关自动识别」单键临时切换、只对本次截图生效，关闭后单击不选中、只能拖拽框选）、局部脏矩形重绘、双层悬浮工具栏（撤销 / 重做只在有可撤销或可重做的步骤时显示在最左端：截图工具栏靠选区右缘对齐，它们出现时只向左伸出；贴图编辑、拼图编辑与拖动过的工具栏按 `ToolbarView.leadingUndoWidth` / `hiddenUndoWidth` 补偿位置，其余按钮不跳动）、长截图会话与自动滚动（预览面板纵向放在选区两侧、横向放在上下，定位框与取景框同色；自动滚动的合成滚轮事件带 `scrollCount`，否则开了「反转方向」的 Mos 会把它翻成向上并放大；仍被其他工具翻转时，会话发现内容接到开头就反向，并记住方向直到退出；自发事件带标记，不会被「用户往上拨就停止」的监听误停）、原位识字与原位翻译。
  - `Pin/`：置顶无焦点干扰贴图窗口池（Live Text 划词、鼠标穿透、`⌘+拖拽` 直投 PNG、原位二次标注）；拖动和拉伸时跳过系统「顶边不进菜单栏」的约束（`constrainFrameRect`），否则上下排列的多屏之间往上拖会卡在菜单栏处，松手后再补做一次约束。
  - `Recording/`：镂空穿透选区录屏会话、倒计时圆环、录制控制栏与裁剪器。
  - `Collage/`：多图拼接工作室（侧栏分为布局 / 样式 / 角标与水印 / 导出，间距在宽松与紧凑之间按需取值，放不下才滚动；底色用快捷色板与「更多颜色」取色弹窗；导出按 0.25–2× 等比缩放）、内嵌二次标注；看大图交给系统快速查看（`CollageQuickLook` 先写临时 PNG，面板或窗口关闭即删）。
  - `Shelf/`：顶部高密度暂存架（最近截图、录屏、拖拽文件与文本便签）。
  - `OCR/`：Vision 离线识字提取器（`VisionTextExtractor`：文字、二维码 / 条码与表格结构，超长图分段识别后按归属区合并；识字、扫码与一键隐码由 `VisionWorkerHost` 按需拉起的 `--vision-worker` 子进程执行，闲置 25 秒退出以归还模型内存，子进程不可用时回退到主进程；系统第一次编译模型要 20 秒左右，编译结果按系统版本缓存，`VisionModelPreparation` 记下已为哪个系统版本编好，没编好时等足编译时间（中途结束会丢掉进度），启动约 45 秒后在后台预热，用户等编译超过 3 秒时提示）、双栏 OCR 识字对照窗（左栏原图按比例缩放留白，`LiveTextImageView` 通过 `contentsRect(for:)` 把原图实际区域告诉系统实况文本图层，否则高亮字块与拖选会偏进留白）、多引擎云 OCR 与 LaTeX 公式识别服务及 `WKWebView` KaTeX 预览（先显示离线 MathML；KaTeX 样式表、脚本与这条公式用到的字体都就绪后才替换，否则字体下载期间公式会整块隐形）。
  - `Translation/`：Apple 原生离线翻译桥接、LLM SSE 流式与主流云翻译客户端、翻译调度与语言选择器；文本翻译小窗（`TextTranslateWindow` / `Layout` / `Actions` / `Cards`：源语种只在窗口内生效、不写全局，截图翻译始终自动检测；复制与 `⌥↩` 回填只取已完成的译文；原文、词典与译文卡按内容定高，几个字只占一行高，多引擎放不下时滚动条在卡片右侧的窗口留白里，不压住卡片按钮）、`SelectionTextGrabber` 划词取词（先读辅助功能选区，读不到再借剪贴板复制：先点应用菜单里的「拷贝」，不发按键；只有鼠标下或焦点处是文字元素、或是已知终端 / 编辑器时才合成 `⌘C`，`⌥↩` 回填的 `⌘V` 同理，否则提示用户手动复制或粘贴。合成按键只带 ⌘ 标记，远程桌面、虚拟机会把它转发成裸字符，而它们的画面在本机没有文字元素，所以不需要远程软件名单；剪贴板过大存不下快照时不复制、上一次取词与还原未结束时忽略新触发、等写入 0.5 秒后再观察 1 秒迟到写入并还原）与 `SystemDictionaryAndTTS` 系统词典查词及朗读。
  - `Settings/`：4 标签设置窗口（通用 / 快捷键 / 识字与翻译 / 模型与服务；主控制器沿用旧名 `TranslationSettingsWindow`）、设置读写边界 `SettingsPersistence`、热键冲突体检与添加服务弹窗，以及设置、拼图、权限引导共用的 Geek 自绘控件和它们的旁白 / 键盘支持（`GeekControlAccessibility`）。
  - `Debug/`：仅 Debug 构建的离屏检查：`--debug-render-settings` 的窗口渲染与截断审计、实况文本对位、设置保存次数审计。
  - `System/`：`MSnipOptionPopover` 全应用统一下拉菜单（换到另一个下拉时旧菜单立即关闭，关闭回调按弹出序号只清理自己）、Carbon/CGEventTap 全局热键、剪贴板/保存面板、全局外观协调、权限引导、Toast HUD、悬浮速览卡、诊断日志接入（`DiagnosticLogging`）与检查更新（`UpdateChecker`：打开设置面板或展开状态栏菜单超过 10 分钟冷却后静默检查一次并复用 ETag，有新版时点亮设置窗左上角版本胶囊并原位刷新菜单顶部入口；点击更新前若缓存超过 30 秒先核对 `releases/latest` 防止连续发版后误装旧包；后台不轮询、开发构建不联网）。
- `Sources/MSnipTests/`：零外部测试框架依赖的自动化单测套件（兼容仅安装 CommandLineTools 的环境）。
- `Resources/<语言>.lproj/`：`Localizable.strings`（英文译文表，键为源码中的中文原文）与 `InfoPlist.strings`（权限说明）；繁体中文没有全量译文表，`zh-Hant.lproj` 里的 `Phrases.strings`（简体片段 → 台湾繁体片段的词组规则，每条都是片段单独转换的结果，套在任何文字上都成立）与 `Localizable.strings`（规则表达不了的整条译文）都由 `swift scripts/generate-zh-hant.swift` 生成，用语改 `scripts/zh-hant-terms.tsv`，不要手改；`bundle.sh` 去掉整行注释后以 UTF-8 文本拷入 App（比二进制 plist 小约 20%），因此注释必须写在单行 `/* … */` 内；除 `InfoPlist.strings` 外的表再用 LZMA 压成 `<名称>.strings.lzma`（约省 2/3，由 `MSnipL10n.loadTable` 解压读取），`InfoPlist.strings` 由系统读取，保持原样。
- `scripts/`：`bundle.sh`（单文件行数守门、按芯片单架构构建（默认本机架构，`--arch x86_64` 交叉编译 Intel 版；arm64 ≤ 3.6 MB、x86_64 ≤ 5.0 MB 体积守门）、纯矢量图标 `.icns` 生成（切片存为调色板 PNG，超过 256 色的大尺寸只合并抗锯齿边缘色，误差超限自动回退真彩）与签名；本地构建也开启加固运行时，`--release` 改用 Developer ID 签名并公证）、`notarize.sh`（Developer ID 签名、Apple 公证、盖章与 Gatekeeper 复核）、`install.sh`（本机安装须带 `--rebuild` 走本机固定证书签名，避免误装 ad-hoc 包清掉权限）、`setup-cert.sh`、`generate-zh-hant.swift`（经 OpenCC `s2twp` 与台湾用语表算出每个键的繁体译文，再反推成词组规则（只取片段单独转换的结果）与少量整条译文，并按运行时的算法逐条核对与译文一致，需 `brew install opencc`；重复运行结果逐字节相同）、`update-cask.sh`（按 Release 上 arm64 与 x86_64 两个包生成按芯片分发的 Cask，并核对包内版本与架构）。
- `.github/workflows/`：`ci.yml`（行数守门、单测与 arm64 / x86_64 打包；只改 `Casks/`、`docs/` 或 Markdown 时不运行，推送标签也不运行，同一分支或 PR 有新提交时取消旧任务）、`release.yml`（推送 `v*` 标签时签名公证、上传草稿 Release 并提 Cask PR；仓库变量 `MSNIP_RELEASE_SIGNING=true` 才运行，配置见 `docs/RELEASING.md`）。

## 3. 代码铁律
1. **按模块内聚组织（硬护栏 ≤ 800 行）**：同一类或同一完整职责模块优先放在同一文件（推荐 200–600 行），避免为机械凑行数将单模块过度切碎；同时任何 `.swift` 源文件不得超过 800 行，超出时按清晰边界拆分。
2. **零第三方 Package 依赖**：`Package.swift` 的 `dependencies` 保持为空，仅链接 macOS 系统内置框架。注意体积：标准库 SIMD 的泛型类型转换（如 `SIMD16<UInt8>(clamping:)`）在 `-Osize` 下每处会特化出约 50 KB 代码，改成逐分量转换即可；改完看 `bundle.sh` 输出的 App 总大小，增量异常时用链接映射表（`-Xlinker -map`）按函数对比。Apple 芯片版打包时共用保存和恢复寄存器的机器码，以控制签名后体积。
3. **坐标系明确区分**：
   - 视图与鼠标交互使用窗口逻辑点（`CGPoint` / `CGRect`，在 `isFlipped = true` 的覆盖层视图中统一为**左上角原点**）；
   - 最终导出与马赛克/毛玻璃采样按屏幕 `backingScaleFactor` 换算为物理像素，严禁 Retina 模糊失真。
4. **内存零驻留**：截图/录屏/预览会话结束后必须释放所有全屏 `CGImage`、临时暂存文件、渲染切片缓存与子进程窗口引用。设置、拼图、识字、公式与权限引导这类偶尔打开的窗口用 `OnDemandWindowSlot` 关窗即释放（控制器遵循 `ReleasableWindowOwner`，在 `windowWillClose` 末尾调用 `onWindowClosed`），不要写成 `lazy var` 常驻；新增此类窗口时加进 `--debug-render-settings` 的回收检查（控制器渲染后未被销毁、即存在循环引用时以退出码 3 结束）。注意：首次打开窗口后系统会缓存字形、SF Symbols 与色彩转换表（约十几 MB，内存紧张时由系统回收），这部分不是泄漏，也无公开接口可主动释放。
5. **日志只记事件不记内容**：失败路径用 `MSnipLog` 记录事件、计数、状态码与 `error:`；绝不传入截图内容、识别/翻译/剪贴板文本、API Key、接口地址或完整路径，也不在鼠标移动、逐帧编码等高频路径打日志。
6. **界面文案走 `L()`**：用户可见文案写成 `L("中文原文")`，带参数的写成 `L("已复制 %@ 项", count)`（只用 `%@`，不要插值进键），并在 `Resources/en.lproj/Localizable.strings` 补英文（繁体不用补：新键不重新生成也能正常显示，运行时按 ICU 逐字转换，再套上对任何文字都成立的词组规则；装了 OpenCC 时运行 `swift scripts/generate-zh-hant.swift` 重新生成，新键的台湾用语才齐全）；数量可能是 1 的英文译文写成 `item(s)`，`MSnipL10n.format` 会按它前面最近的数量参数自动变成 `1 item` / `3 items`；`swift run MSnipTests` 会拦下缺译、多余键、占位符不一致与仍含中文的译文。日志、发给模型的提示词、用于匹配或持久化的字符串不包 `L()`。固定宽度的按钮与分段控件用 `widthFitting(atLeast:)` / `fittingWidth` 给较长译文留位（`GeekTheme.drawText` 放不下时会先缩字到 82% 再截断，`GeekButton` 截断时自动补完整提示，分段控件放不下自动按文字宽度分配，这些只是兜底）。改完界面必须运行 `swift run MSnip --debug-render-settings <目录> --lang en`（中文去掉 `--lang en`、繁体改成 `--lang zh-Hant` 各跑一次）：它会离屏渲染各窗口并输出 `truncation-report-*.txt`，有任何截断时以退出码 2 结束，报告清零才算完成；新增窗口或弹窗时把它加进渲染清单。显示服务名用 `TranslationProviderProfile.displayName`（内置默认名随界面语言翻译），不要直接显示 `name`。
7. **自绘控件要能用旁白和键盘操作**：设置窗口的 Geek 控件在 `Settings/GeekControlAccessibility.swift` 里提供旁白的类型、名称、值与按下 / 增减动作，以及键盘操作（系统打开「键盘导航」后 Tab 可达并显示焦点环，空格 / 回车触发，分段与滑块用方向键；鼠标按下时不接收焦点，不打断正在编辑的输入框）。新增可交互的自绘控件要在这里补齐；没有文字的控件由 `GeekAccessibility.linkRowLabels` 自动配上同一行左侧的标签，配不上时显式 `setAccessibilityLabel`。`--debug-render-settings` 发现缺名称或键盘 / 旁白操作失效时以退出码 6 结束，并输出 `a11y-report-*.txt`（类型｜名称｜值）供核对配对是否正确。
8. **联网要写进隐私说明**：除用户自己配置的云服务外，新增任何网络请求都要同步更新 README.md 与 README_ZH.md「会联网、上传截图或收集数据吗？」一节，并在设置里提供开关。
9. **本机安装必须带 `--rebuild` 保留系统权限**：本机安装或更新 `/Applications/MSnip.app` 必须执行 `bash scripts/install.sh --rebuild`（走 `--local-cert` 本机固定证书签名）；严禁在运行 `bash scripts/bundle.sh`（会在 `dist/MSnip.app` 留下 ad-hoc 临时签名包）之后不带 `--rebuild` 直接执行 `bash scripts/install.sh`，否则会把 ad-hoc 包装入 `/Applications` 并触发 `tccutil reset` 清空屏幕录制与辅助功能权限。

## 4. 常用命令
```bash
swift build                             # Debug 编译检查
swift run MSnipTests                    # 运行全部核心几何/撤销栈/渲染/长图/录屏/翻译单测（约 10 秒：Package.swift 让调试构建也优化编译 MSnipCore，不优化时要两分多钟）
bash scripts/bundle.sh                  # 本机单架构极致瘦身打包（约 3.5 MB，上限 3.6 MB）
bash scripts/bundle.sh --arch x86_64    # 交叉编译 Intel 版（≤ 5.0 MB）；不加参数打本机架构
bash scripts/bundle.sh --arch arm64 --release  # 发版包：Developer ID 签名 + Apple 公证（需证书与凭据，见 docs/RELEASING.md）
bash scripts/install.sh --rebuild       # 用本机固定证书重编并安装启动至 /Applications/MSnip.app（必带 --rebuild，防止误装 bundle.sh 留下的 ad-hoc 包而清空权限）
swift scripts/generate-zh-hant.swift    # 按英文表的键重新生成繁体词组规则 Resources/zh-Hant.lproj/Phrases.strings 与整条译文 Localizable.strings（需 brew install opencc；用语改 scripts/zh-hant-terms.tsv）
bash scripts/update-cask.sh             # 上传 Release 后，用线上 arm64 / x86_64 两个 Zip 重新生成 Casks/msnip.rb
swift run MSnip --debug-render-settings /tmp/shots --lang en  # 仅 Debug：离屏渲染设置窗口（含各服务/引擎表单与三个弹窗）、权限引导、各工具栏、速览卡、暂存架与拼图窗口，并做截断审计、窗口控制器回收检查与识字窗口实况文本对位检查（只读，不碰用户配置；有截断退出码 2，控制器未释放退出码 3，高亮字块与拖选偏离原图退出码 4，设置表单联动出错（切换服务后密钥仍以明文显示、改导出格式后文件名示例未刷新）退出码 5，控件缺旁白名称或键盘 / 旁白操作失效退出码 6）
```

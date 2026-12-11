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
  - `ScrollFrameDigest.swift` / `ScrollOverlapVerifier.swift`：提取逐行亮度、色度、边缘特征。重叠区分块核对多个候选位移，避开固定栏和局部动画。`unfollowedTop` 标出没有跟着正文移动的顶部行，裁条带和修补右缘滑块时用；两帧对应行都有笔画并且对上才算跟着正文走，毛玻璃顶栏的平底行碰巧对上空白不算。`ScrollStitcher.swift` / `ScrollRevisitIndex.swift` 保留单向拼接接口和对应测试。失步后只接有重叠的条带。
  - `ScrollViewTracker.swift` / `ScrollStaticMask.swift`：在 16 个横向分区提取跨多行的地标，并用重叠区的字迹再核对。回看用有内存上限的历史记录。位置含糊或跟丢时先保留已确认的长图，提示往回滚。重新定位后只补能逐帧连到已知位置的缓存帧。固定栏、侧栏和右缘滚动条从正文证据里排除。内嵌演示自行播放时，逐区检查它四周原地不动的笔画。`ScrollInsetPanel.swift` 从原始取景的长侧边和横边识别大卡片，矮选区裁剪时保留边界。写入前用两帧各自唯一的卡外笔画核准页面位移，卡片两侧露出完整分区时，至少一侧也要有随页面移动的证据。标题和说明随卡片独自移动时暂停。两张并排占位图之间的栏缝会把它们分开。固定外页的原帧复现见 `docs/LONGSHOT_REFACTOR_HANDOFF.md` §0。矮选区从已锁定的边缘续接时，中央动效可能盖掉多数轮廓。可用两帧中各自唯一的原色地标核对位移，四个横向区域都要有分散的笔画，还要对上生成地标时跳过的行。
  - `ScrollSidePanels.swift` / `ScrollPanelCoverage.swift`：两帧同一位置有固定笔画、正文按已知位移滚动时，逐列区分侧栏与正文。连续多步核验侧栏，正文的周期图案要用不同步长区分。确认后继续检测：另一侧滚过页头才吸顶、或同侧认出更宽的侧栏时另加一份，用它自己的锚点帧和覆盖范围，先前的照旧补画；新留白须整段落在原留白靠正文一侧，多出的列里还要有原地不动的笔画（不算底部横幅）。后加的一侧同样按首帧对齐到吸顶前的位置，两侧分开对齐、只比新加的列，覆盖范围一直延到确认它的那一帧。对齐时两帧原地相同的笔画（盖在侧栏上的悬浮按钮）不算证据；横贯的分隔线一条就占上百个采样点，按点数比不过时改为逐行表决。首帧没拍到的那截侧栏挪到吸顶处时，其中和首帧原地相同的成片笔画按列补底色，悬浮按钮只留首帧那一份。按页面坐标保留一份固定目录，侧栏剩余部分按各列底色补齐。侧栏滚过页头才吸顶时，首帧已拍到的交界沿用原像素，保留分隔线及文字抗锯齿。到页头、广告或页脚时，左右分别核对侧栏实际覆盖的页面行。截图中途出现底部横幅时，分别按首帧和锚点帧实际可见的位置取目录，避免把横幅画进长图中段。定位吸顶前的侧栏时，先按行记下垂直笔画的采样点，各个位移只比对两帧笔画的并集。候选须同时对上笔画边缘上下两个像素，避免把后来出现的目录移到早先的横线上。页脚有淡色网纹和动画时，按连续四行在两帧中的页面位置与原位分别核对。几列分散的网纹随正文走就保留原图，仍在原位的目录笔画继续去重。同一行既有固定笔画又有随页滚动的浅纹时，按四列记录实测色块。导出条带与色块逐像素相同时保留浅纹，每侧最多记 4096 片。 截图中途出现通栏底部横幅时，在四个横向分区核对栏边和贴边阴影。侧栏锚点取横幅上方最后一行，横幅本身按末帧原像素保留，撤回时恢复上一步的边界。会话中途露出的顶栏可能带固定按钮；认定侧栏须在这两帧的顶栏以下也找到原地不动的笔画。矮选区快速起步时，两次选区之间的分隔线可能只在上下文露出。整条横线在两帧中都横贯页面、按正文位移换了位置时，侧栏补底色会保留这行原像素。
  - `ScrollFloatingOverlays.swift`：从两帧中找原地有轮廓、按正文位移却对不上的小块，例如悬浮按钮或客服气泡。最近条带里它盖住的地方，用前后帧中同一页面位置的干净正文修补。框的中心须避开可能有毛玻璃顶栏的区域，边缘则按完整轮廓保留。从顶部补画时，若另一帧被挡且框外整行留白，框内各像素还须接近框边实测的底色。毛玻璃把窄列字迹模糊成灰带时，继续等干净帧。
  - `ScrollContextBand.swift`：`ScrollContextStitcher` 是会话入口。用户闲置（`ScrollInputActivity`：开始截图后超过 1 秒没有滚轮、按键、鼠标按下或拖动）时变了的帧不定位、不写入；还没滚动过时另留一份闲置画面，开始滚动后的新帧能和它核准位移才改从它起拼，闲置时弹出又被点掉的窗口不会顶替首帧。选区矮于 400 点时，应用与回放共用 `ScrollContextGeometry.plan`，在同一窗口内按窗口高度的 80% 取常规上下文（至少 400 点），另可多采半个选区的高度，总取景上限 1000 点。选区可以比窗口多出至多 16 点（从屏幕边缘拖起时常见）。选区离窗口上沿或下沿不到窗口高度的 10% 时取整个窗口；居中的选区不这样取，窗口边上滚动时收起的顶栏会落进快甩的重叠区。没启用上下文时记日志。常规区和整帧须分别核准同一位移，额外采到的每一端都须有同速滚动的笔画，才把这些边缘用于拼接。备用边缘里有固定顶栏时，只核对从常规区到栏边连续可见的笔画。已看到大步滚动、候选范围却还接不上首帧时，留下首帧等后续滚动再定范围。开始滚动时逐行核对上下文，从选区往外只借随正文移动的连续行，分屏、工具栏、静止目录和视频不能单独决定位置。候选帧要独立拷贝，避免占住 ScreenCaptureKit 的四帧队列。裁剪前核对原始取景尺寸，流的尺寸中途改变时暂停并隐藏预览定位框，原尺寸恢复且正文重新对齐后续接。上下文晚一两步才认出时，从首帧重拼并逐帧核对选区已锁定的位置。画布两端都保住才切换，撤回会清除这些候选帧。一次就滚到页尾时，有唯一地标且上下重叠区各自都能逐行对上即可接入。第一步滚过整个矮选区时，两端相同的按钮容易给出假重叠。若上下文的两段正文独立确认了更远的落点，先让窄帧暂停，扩大取景后仍须核准这个坐标才能接上。取景拍进窗口顶栏、页头时，只在选区所在、连续跟着走的一段（至少 400 行）里核对这两段正文。定下上下文之前，选区自己找到的位移超过选区高度的一半时，要用整帧核对它与选区最近一次锁定的那一帧（`supports`）：整帧地标不能指向别处，选区外较大的一侧还要有成段跟着走的有字行（窗口边和选区之间常是吸顶栏，不算），核准不了按跟丢处理。选区一端压在吸顶栏下时，那几行在整帧里不参与核对，定上下文时也一样。导出与预览裁到选区，固定目录只复制选区里真正看见的那段。滚到页顶或页底、继续往外推时（`edgeMark` 记下起点画面，`checkEdge` 隔一会儿核对；自动滚动停住时用 `confirmEdge`），画面连续两次停在同一处、同一页面位置的内容没有成片变化（滚动驱动的动画不算到头），才认定这一端到头。触控板回弹会先把页面拉出页端再弹回，这一端接长后又退回、且不超过采集画面的 1/3 时照样认定。认定后这一端按当时那一帧截齐：补上上下文里跟着页面走的行，原地不动的顶栏、输入框不补，回弹露出的底色去掉，整窗长截图也一样。这一端再变长、撤回这一端或重来时恢复裁剪。横向拼接只用选区。 横向快甩、失步和折返之后，预览和导出都按选区内的原始列核对。
  - `ScrollLayoutGuides.swift`：首步文字地标提出位移、但动画让整段核对不过时，找横跨正文的三条不等距分隔线。它们只容许一个位移，且至少两个横向分区的文字与同方向的逐行搜索都同意才起步。逐行搜索同时比较次优位移，周期图案中误差接近时放弃。等距表格或两个分区给出冲突位移时继续等待。 已锁定的边缘继续向外拼时，每条线还须横跨四个分区。一个内侧分区有独立动画时，须两侧及第三个分区与逐行搜索都同意。逐行搜索无定论时，须至少两个分区各自在上下半屏核准，且没有分区指向其他位移。
  - `ScrollForegroundLayout.swift`：写入端已锁定时，若大块纯底色上的标题随滚动淡入，按留白分开核对段落。至少两处相隔的图文要用各自唯一的多行原色笔画确认同一位移。其他段落的轮廓也须跟着走，且各自略快和略慢的标题都能对上。若只有局部演示在滚动，同一批列上演示外有两段正文原地没动，位置跟踪器暂停写入。
  - `ScrollMotionEvidence.swift`：在实际写入端核对重叠区内分散的彩色笔画。多处正文一致指向候选附近的另一个位移时才纠正。一块演示和周围正文各走不同距离、且无法判断页面位置时暂停。走得少的一片后来停在原位移不动、页面却又多滚了 16 px 以上，说明它是滚到位就吸住的侧栏或顶栏，按原位移接上。等高色板可能让候选偏掉一整行。候选连两成笔画都解释不了时，才搜索更远的位移，再逐点比较两个位置预期颜色不同的地方，要求分布在多行多列、且有悬浮物外的正文可以复核。若遮罩外的笔画大多原地不动，局部动画不能决定页面位移。每端只弱引用争议帧，后续须从争议区域以外找到证据才接上。连续失步后跨过大段视口时，对实际写入端再次核对。只丢一帧却只剩四分之一或更少正文重叠时，也须有分散的正文或底纹作为证据。只有同一片单色标题在移动时，保留原端点，等用户滚回可以核准的位置。窄字外围若有随页面移动的浅色纹理，重叠区的颜色要一致，并在两帧里以至少四个分散的背景列各自找到唯一的落点。旧浮层框挡住全部采样点，逐行搜索又提出另一处落点时，在当前两帧重测遮挡，再核对两个位置预期颜色不同的像素。
  - `ScrollBidirectionalStitcher.swift` / `ScrollPageCanvas.swift`：首帧顶部取页面坐标 0，向上为负。上下扩展同一张画布，折返越过起点后继续核对最外端的重叠。条带取自有干净正文的帧，顶底栏各保留一份。矮选区两次取景重叠时，接缝优先采用在用户选区内拍到的行，上下文补齐两次选区之间的空缺。页顶横跨正文的固定分隔线保留整行，侧栏补色从线下开始。往上滚过发现侧栏的那一帧后，若两侧侧栏都从工作区顶部（固定顶栏、毛玻璃顶栏以下）起就实测为原地不动，侧栏副本改放在长图最上面一屏、取最上面一帧的样子，从页面中间开始截和从页顶开始截得到同一张图；页头把侧栏往下推时仍留在原处。预览、导出和像素上限共用裁剪范围，采集队列与预览共用同一张加锁的画布，端点、回看和撤回共用不可变的帧摘要或地标。撤回按值恢复相应方向的边界和补画前的条带。横向长图先旋转帧再走同一流程。失步和重新定位的第一帧会立即刷新预览定位框。`ScrollPageEffectsTests` 另有登录弹窗覆盖正文、关闭后上下回滚的整图比对。修改后跑 `ScrollRealWorldTests`、`ScrollPageEffectsTests`、`ScrollContextBandTests` 及下方真实网页回放。
  - `ScrollAutoPilot.swift`：自动滚动的节奏（纯状态机）。每步滚采集帧高的 40%（首步 25%），等画面停稳再看拼接进度，并按实际接上的像素修正一个滚轮单位滚多远。跟丢时先停下，至少等 0.8 秒让出场动画演完，常能自己对齐；仍对不上才往回滚本步的七成，重新对齐后步长减半；两次都找不回才暂停，交给用户。连续两步没有进展、且 1.5 秒没有移动才算到底。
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
  - `Localization.swift`：`L()` 界面文案本地化（中文原文作键、只认 `%@` 占位符的防崩溃格式化）与界面语言偏好 `MSnipInterfaceLanguage`。
- `Sources/MSnip/`：macOS AppKit 平台接入层：
  - `App/`：菜单栏 `NSStatusItem`、应用主控制器生命周期、快存与各子会话路由；`AppOCRRouting.swift` 是识字的统一出口（静默识字时提示一直显示到出结果，两秒后带上已等待秒数，可点「改看双栏」放弃静默改开双栏）。
  - `Config/`：本地 JSON 偏好配置、导出导入/诊断报告与开机自启封装（`SMAppService` / `LaunchAgents`）。
  - `Capture/`：`ScreenCaptureKit` 缓存过滤器抓屏、独立窗口透明阴影截图、`SCStream` 局部流采样与三层区域探测器。还没有录屏授权记录时不调用 ScreenCaptureKit（`ScreenCapturer.hasTCCRecord`，按代码签名 CDHash 记录）：第一次调用会立刻弹出系统授权框，和自己的提示、拖动引导同时出现；授权只走权限引导，用户从引导卡片拖入列表后才用它实时确认是否生效。引导在确认真的缺少权限后，先用 `tccutil reset` 清掉旧记录再打开系统设置（不论签名方式：ad-hoc 包升级后、或本机证书包遇到同一台 Mac 上 ad-hoc 包留下的、绑定旧 CDHash 的记录，都会出现「开关开着却不生效、怎么拨都加不上」）。
  - `Overlay/`：全屏冻结覆盖层窗口、自动吸附平滑过渡（设置里可关闭，`autoSnapEnabled`；截图中按「开 / 关自动识别」单键临时切换、只对本次截图生效，关闭后单击不选中、只能拖拽框选）、局部脏矩形重绘、双层悬浮工具栏（撤销 / 重做只在有可撤销或可重做的步骤时显示在最左端：截图工具栏靠选区右缘对齐，它们出现时只向左伸出；贴图编辑、拼图编辑与拖动过的工具栏按 `ToolbarView.leadingUndoWidth` / `hiddenUndoWidth` 补偿位置，其余按钮不跳动）、长截图会话与自动滚动（选区矮于 400 点时在选区所在窗口里往上下多截一段用来对齐，见 `ScrollContextBand.swift`；会话监听窗口内（没有上下文时为选区内）的滚轮，每阵滚动只在开头取一次到头标记，取不到时 0.2 秒内不重试，不在每个滚轮事件上等拼接队列；同一方向累计滚动至少 24 点（逐格滚轮每格按 40 点计）后每 0.15 秒核对一次，最多等到最后一次滚动后 1.5 秒，认定后补上框外的行；自动滚动停在底部时直接核对；刚推到页端就按完成时导出最多推迟 0.8 秒；预览面板纵向放在选区两侧、横向放在上下，定位框与取景框同色；自动滚动按 `ScrollAutoPilot` 的指令以 60 Hz 发送，拼接结果由会话转告它；合成滚轮事件带 `scrollCount`，否则开了「反转方向」的 Mos 会把它翻成向上并放大；仍被其他工具翻转时，会话发现内容接到开头就反向，并记住方向直到退出；自发事件带标记，不会被「用户往上拨就停止」的监听误停；`LongShotInputGate` 读系统记录的最近一次输入时间，只有时间、不需要权限，开始截图时读不到可信时间就不启用闲置判断）、原位识字与原位翻译。 暂停时提示先关闭挡住正文的弹窗，再往回滚到已截内容。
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
- `Resources/<语言>.lproj/`：`Localizable.strings`（英文译文表，键为源码中的中文原文）与 `InfoPlist.strings`（权限说明）；`bundle.sh` 去掉整行注释后以 UTF-8 文本拷入 App（比二进制 plist 小约 20%），因此注释必须写在单行 `/* … */` 内；`Localizable.strings` 再用 LZMA 压成 `Localizable.strings.lzma`（约省 2/3，由 `MSnipL10n.loadTable` 解压读取），`InfoPlist.strings` 由系统读取，保持原样。
- `scripts/`：`bundle.sh`（单文件行数守门、按芯片单架构构建（默认本机架构，`--arch x86_64` 交叉编译 Intel 版；arm64 ≤ 3.6 MB、x86_64 ≤ 5.0 MB 体积守门）、纯矢量图标 `.icns` 生成（切片存为调色板 PNG，超过 256 色的大尺寸只合并抗锯齿边缘色，误差超限自动回退真彩）与签名；本地构建也开启加固运行时，`--release` 改用 Developer ID 签名并公证）、`notarize.sh`（Developer ID 签名、Apple 公证、盖章与 Gatekeeper 复核）、`install.sh`（本机安装须带 `--rebuild` 走本机固定证书签名，避免误装 ad-hoc 包清掉权限）、`setup-cert.sh`、`update-cask.sh`（按 Release 上 arm64 与 x86_64 两个包生成按芯片分发的 Cask，并核对包内版本与架构）。
- `.github/workflows/`：`ci.yml`（行数守门、单测与 arm64 / x86_64 打包；只改 `Casks/`、`docs/` 或 Markdown 时不运行，推送标签也不运行，同一分支或 PR 有新提交时取消旧任务）、`release.yml`（推送 `v*` 标签时签名公证、上传草稿 Release 并提 Cask PR；仓库变量 `MSNIP_RELEASE_SIGNING=true` 才运行，配置见 `docs/RELEASING.md`）。

## 3. 代码铁律
1. **按模块内聚组织（硬护栏 ≤ 800 行）**：同一类或同一完整职责模块优先放在同一文件（推荐 200–600 行），避免为机械凑行数将单模块过度切碎；同时任何 `.swift` 源文件不得超过 800 行，超出时按清晰边界拆分。
2. **零第三方 Package 依赖**：`Package.swift` 的 `dependencies` 保持为空，仅链接 macOS 系统内置框架。注意体积：标准库 SIMD 的泛型类型转换（如 `SIMD16<UInt8>(clamping:)`）在 `-Osize` 下每处会特化出约 50 KB 代码，改成逐分量转换即可；改完看 `bundle.sh` 输出的 App 总大小，增量异常时用链接映射表（`-Xlinker -map`）按函数对比。Apple 芯片版打包时共用保存和恢复寄存器的机器码，以控制签名后体积。
3. **坐标系明确区分**：
   - 视图与鼠标交互使用窗口逻辑点（`CGPoint` / `CGRect`，在 `isFlipped = true` 的覆盖层视图中统一为**左上角原点**）；
   - 最终导出与马赛克/毛玻璃采样按屏幕 `backingScaleFactor` 换算为物理像素，严禁 Retina 模糊失真。
4. **内存零驻留**：截图/录屏/预览会话结束后必须释放所有全屏 `CGImage`、临时暂存文件、渲染切片缓存与子进程窗口引用。设置、拼图、识字、公式与权限引导这类偶尔打开的窗口用 `OnDemandWindowSlot` 关窗即释放（控制器遵循 `ReleasableWindowOwner`，在 `windowWillClose` 末尾调用 `onWindowClosed`），不要写成 `lazy var` 常驻；新增此类窗口时加进 `--debug-render-settings` 的回收检查（控制器渲染后未被销毁、即存在循环引用时以退出码 3 结束）。注意：首次打开窗口后系统会缓存字形、SF Symbols 与色彩转换表（约十几 MB，内存紧张时由系统回收），这部分不是泄漏，也无公开接口可主动释放。
5. **日志只记事件不记内容**：失败路径用 `MSnipLog` 记录事件、计数、状态码与 `error:`；绝不传入截图内容、识别/翻译/剪贴板文本、API Key、接口地址或完整路径，也不在鼠标移动、逐帧编码等高频路径打日志。
6. **界面文案走 `L()`**：用户可见文案写成 `L("中文原文")`，带参数的写成 `L("已复制 %@ 项", count)`（只用 `%@`，不要插值进键），并在 `Resources/en.lproj/Localizable.strings` 补英文；数量可能是 1 的英文译文写成 `item(s)`，`MSnipL10n.format` 会按它前面最近的数量参数自动变成 `1 item` / `3 items`；`swift run MSnipTests` 会拦下缺译、多余键、占位符不一致与仍含中文的译文。日志、发给模型的提示词、用于匹配或持久化的字符串不包 `L()`。固定宽度的按钮与分段控件用 `widthFitting(atLeast:)` / `fittingWidth` 给较长译文留位（`GeekTheme.drawText` 放不下时会先缩字到 82% 再截断，`GeekButton` 截断时自动补完整提示，分段控件放不下自动按文字宽度分配，这些只是兜底）。改完界面必须运行 `swift run MSnip --debug-render-settings <目录> --lang en`（中文去掉 `--lang en` 再跑一次）：它会离屏渲染各窗口并输出 `truncation-report-*.txt`，有任何截断时以退出码 2 结束，报告清零才算完成；新增窗口或弹窗时把它加进渲染清单。显示服务名用 `TranslationProviderProfile.displayName`（内置默认名随界面语言翻译），不要直接显示 `name`。
7. **自绘控件要能用旁白和键盘操作**：设置窗口的 Geek 控件在 `Settings/GeekControlAccessibility.swift` 里提供旁白的类型、名称、值与按下 / 增减动作，以及键盘操作（系统打开「键盘导航」后 Tab 可达并显示焦点环，空格 / 回车触发，分段与滑块用方向键；鼠标按下时不接收焦点，不打断正在编辑的输入框）。新增可交互的自绘控件要在这里补齐；没有文字的控件由 `GeekAccessibility.linkRowLabels` 自动配上同一行左侧的标签，配不上时显式 `setAccessibilityLabel`。`--debug-render-settings` 发现缺名称或键盘 / 旁白操作失效时以退出码 6 结束，并输出 `a11y-report-*.txt`（类型｜名称｜值）供核对配对是否正确。
8. **联网要写进隐私说明**：除用户自己配置的云服务外，新增任何网络请求都要同步更新 README.md 与 README_ZH.md「会联网、上传截图或收集数据吗？」一节，并在设置里提供开关。
9. **本机安装必须带 `--rebuild` 保留系统权限**：本机安装或更新 `/Applications/MSnip.app` 必须执行 `bash scripts/install.sh --rebuild`（走 `--local-cert` 本机固定证书签名）；严禁在运行 `bash scripts/bundle.sh`（会在 `dist/MSnip.app` 留下 ad-hoc 临时签名包）之后不带 `--rebuild` 直接执行 `bash scripts/install.sh`，否则会把 ad-hoc 包装入 `/Applications` 并触发 `tccutil reset` 清空屏幕录制与辅助功能权限。

## 4. 常用命令
```bash
swift build                             # Debug 编译检查
swift run MSnipTests                    # 运行全部核心几何/撤销栈/渲染/长图/录屏/翻译单测（约 10 秒：Package.swift 让调试构建也优化编译 MSnipCore，不优化时要两分多钟）
swift run -c release Replay --self-test  # 离线回放判定器自身的反例与边界测试
swift run -c release Replay ~/.cache/msnip-memtest/longshot-corpus --compare --expect-cases 126  # 逐帧查无依据的扩展，再核对错行、可读刻度及已有 golden（固定侧栏补底色另计为「侧栏补色」，不算错行；原地不动的块在长图里出现多次另计为「固定元素重复」，暂不计入判定，改动后不应增加；吸顶侧栏放在吸顶处、首帧没拍到的那截另计为「吸顶副本」，不算错行）
swift run -c release Replay ~/.cache/msnip-memtest/longshot-corpus --traj auto  # 模仿自动滚动节奏的轨迹（每步滚视口的 40%，停稳后再截），不在 126 例之内
swift run -c release Replay ~/.cache/msnip-memtest/longshot-corpus --traj tail  # 从页底往上 3000 CSS 像素起自动滚到真正的页底再停 3 帧，核对矮选区在页底补上的行（报告「页端补行」），32 例，不在 126 例之内
swift run -c release Replay ~/.cache/msnip-memtest/longshot-corpus --mode short-top,short-bottom # 贴着窗口上沿（离 72 点，避开吸顶导航栏）或下沿（离 8 点）的矮选区，这时取整个窗口；可与 --traj tail 合用，不在 126 例之内
swift run -c release Replay --desktop-1x chrome-full-uptop /tmp/chrome-full-uptop.png  # 按本机 1× 实测夹具复核导出图高度和逐行刻度
bash scripts/bundle.sh                  # 本机单架构极致瘦身打包（约 3.5 MB，上限 3.6 MB）
bash scripts/bundle.sh --arch x86_64    # 交叉编译 Intel 版（≤ 5.0 MB）；不加参数打本机架构
bash scripts/bundle.sh --arch arm64 --release  # 发版包：Developer ID 签名 + Apple 公证（需证书与凭据，见 docs/RELEASING.md）
bash scripts/install.sh --rebuild       # 用本机固定证书重编并安装启动至 /Applications/MSnip.app（必带 --rebuild，防止误装 bundle.sh 留下的 ad-hoc 包而清空权限）
bash scripts/update-cask.sh             # 上传 Release 后，用线上 arm64 / x86_64 两个 Zip 重新生成 Casks/msnip.rb
swift run MSnip --debug-render-settings /tmp/shots --lang en  # 仅 Debug：离屏渲染设置窗口（含各服务/引擎表单与三个弹窗）、权限引导、各工具栏、速览卡、暂存架与拼图窗口，并做截断审计、窗口控制器回收检查与识字窗口实况文本对位检查（只读，不碰用户配置；有截断退出码 2，控制器未释放退出码 3，高亮字块与拖选偏离原图退出码 4，设置表单联动出错（切换服务后密钥仍以明文显示、改导出格式后文件名示例未刷新）退出码 5，控件缺旁白名称或键盘 / 旁白操作失效退出码 6）
```

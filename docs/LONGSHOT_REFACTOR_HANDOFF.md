# 长截图重构交接文档

> 写于 2026-12-10。给接手长截图重构的 agent：先通读本文，再读仓库根目录的 `AGENTS.md`。
> 本文件没有提交，里面有本机绝对路径；要不要提交由用户决定。

## 0. 进度（2026-12-10）

§6.1–6.4 的回放工具、视口跟踪、双向画布和矮选区上下文已接入 App。跟丢会暂停自动滚动，保留长图，往回滚到已知正文可恢复。取景流意外换尺寸时也会暂停，恢复原尺寸后重新定位。§2–5 记录重构前的问题和测量方法。

- **126 条离线回放从 46 绿、80 红提升到 109 绿、0 黄、17 红。** 原先通过的 46 条全部通过，18 条绝对行号刻度轨迹全部通过。126 张 golden 均已比较，23 张逐像素相同。109 条绿例中，43 条的每一行都能在单张原帧的对应位置找到，66 条仍含局部分区差异或跨帧合成的行。
- **Apple 快甩**的整块和矮选区都从偏移 10158 接到 12000，各补回 1842 行。每个新增行都与一张原帧的对应整行相同。整块输出 13600 行，其中 13468 行有这样的见证。矮选区输出的 12240 行都有整行见证。原帧里的产品图和按钮移动 180 px，两段淡入标题分别移动 176 和 191 px。用相同原帧构造仅上方或仅下方在动的反例，两个选区的四条回放都停在 10158。
- **Tailwind 矮选区**快甩从 10534 接到 12240 行，往返从 8092 接到 8840 行。起步时跨过选区的分隔线穿过右边纹理，补侧栏底色曾擦掉末端的 88 列、连续两行。修复后这 176 个像素与原帧相同。按相邻原帧唯一色块求出的页面位置逐像素复核，两张成图的 29376000 和 21216000 个像素分别都在同页原帧中找到。合成反例也核对了只画到正文边缘的横线和只应出现一次的目录文字。
- **10 条红例在几何上还有重叠时提前暂停**，分别为 Figma 六条、Nature 快甩两条、Booking 轻扫两条。已保留部分的主判坏行均为零。Figma 整块快甩消除了旧版的 62 个越界帧和 853 条坏行，输出的 2422 行均有整行见证。Figma 往返首步的 532 px 可以由整页或嵌入面板的移动同时解释。Nature 首两步正文分别滚动 990、770 px，右栏却先上移 758 px、再下移 160 px。若按正文位置继续，右栏从第 1392 行起三段重影共 13709 个笔画像素，原帧在相同坐标只拍到过横幅或字迹。Booking 轻扫的登录窗从 f042 遮挡到最后一帧，关窗后恢复双向滚动另有 10 项回归断言。
- **Figma 动画中途起截时多拼 532 px 的反例已修复。** 从往返轨迹的 f003 起截，固定外页，只让卡片滚动、让标题与卡片一起滚动，或重建实拍 f004，旧版都向上多拼 532 px。第三种构造与实拍 f004 的 2400 × 1600 个像素全部相同。现在用卡片外的独立笔画核准位移。矮选区把整帧里量到的卡片边界带进裁剪和重拼。三组原帧分别用整屏和 240 px 高的选区正放、倒放、折返。18 次回放的画布范围都停在首帧，导出与各自首选区逐像素相同。另有 4 段各 15 帧的连续变速往返，每一步均保住首屏范围，最终导出逐像素等于首选区。实拍从 f003 起的 96 帧回放分别保住 1600 行和 240 行，两个选区越界帧和坏行均为零。整页实际滚动、暂停后折返、两边留白的居中文章另有合成测试。
- **Chrome 实机往返长图中段的模糊刻度已定位并修复。** 在 1× 屏的 700 点高选区，从页面中间回到页顶再向下滚。对同一批 80 帧单独回放，修复前高度正确，页面坐标 2373 和 2643 开始的两段各有 17 行刻度被擦掉。悬浮物挡住备用帧，修补器就从另一帧的顶部取色。刻度外的正文是一行留白，顶栏里模糊后的刻度也通过了原先的相邻像素检查。现在用疑似浮层两侧实测的底色逐像素复核。修复后的 4660 行成图中，除开头 20 行吸顶栏外，逐行刻度全部正确。两段各 19 行、72 列的像素在同页位置的原帧里均能逐行找到。
- **5 条红例到达两端，仍有主判坏行。** React 整块和矮选区快甩各 2 行，整块往返 66 行。原帧里的分隔线和目录高亮固定在视口。维基整块快甩从 79 条主判坏行降到 6 条，底部 2400 × 268 px 与末帧相同。矮选区余 2 条。两个选区剩下的差异均位于固定目录和分隔线，已按 56 个滚动位置复核。
- **Booking 快甩的两条红例**在原录制坐标下越界。逐对核对 47 张 PNG 后，只有 f004→f005 的记录与图像不符。录制值为 +684 px，16 个横向分区和 8439 个唯一多行特征均支持 +352 px。按逐帧实测位移，整块选区 9874/9874 行、矮选区 8514/8514 行均有原帧整行见证。正式统计沿用原坐标。
- **横向时间线和真实终端帧**也已回放。横向滚过整屏两次失步，首次暂停保住 286 列，回滚跨过起点后继续。最终 516 × 72 px 的原比例预览与导出都逐像素等于原时间线。归档的 101 帧终端录制在 f020 跳过 450 px，最后保住的 990 × 100 px 与首帧选区逐像素相同。

**已安装版本的 24 项实机矩阵首轮通过 23 项。** TextEdit 和 Chrome 各 8 项通过。Chrome 的两种整块往返分别导出 3400 px 和 4660 px，只有吸顶栏挡住的开头 20 行读不出刻度，其余逐行位置正确。TextEdit 整块慢滚在较早一轮只截到 928 px，旧行号检查报了通过。单独复测和本轮矩阵均达到预期的 2500 px。

终端整块慢滚首轮导出 5185 px，单独复测达到预期的 5200 px。两张图从顶端起的 990 × 5185 个像素完全相同，首轮只少了末尾一个 15 px 高的文字行。用复测图重建 700 px 高的视口，末帧分别停在 4485 px 和 4500 px 时，拼接器分别导出 5185 行和 5200 行，每行都有对应输入帧见证。首轮实机没有同步录下采集帧，要定位少截的原因还需复现时核对终端最后显示的位置和 MSnip 收到的末帧。两轮保护脚本均已恢复 15 条历史记录和原剪贴板。

交付版通过 **2202 项单测断言**和 **35 项 Replay 自测**。中英文离屏审计均通过，文字截断均为 0 项。`install.sh --rebuild` 已安装并启动本机证书签名的 Apple 芯片版，3628 KiB。Intel 交叉构建包为 4976 KiB。两个包均通过严格签名验证。

本轮报告在 `~/.cache/msnip-memtest/longshot-reports/20261210-100905-o1fya48s/continuation.FAg3tSSV/`。`desktop-fix.hzPldlWI/corpus.json` 记录当前版本的 126 个判定，`comparison.tsv` 与重构前基线对照。相较修复悬浮物之前，125 份逐例记录完全相同。`sspai-1x/gentle/full` 改动的 201 行中，80 行新增了完整原帧行的见证，先前有整行见证的全部保住。当前固定目录、Chrome 接缝及 Figma 中途起截图像的复核资料也在 `desktop-fix.hzPldlWI/`。Chrome 的 80 帧复现素材在 `panel-final/desktop-coverage/chrome-observer/verified-input/`，用 `Replay <该目录> --filter native-chrome/updown/full` 即可重放。Tailwind 的逐像素核对见上一级 `page-rules.yU7GI6/evidence/tailwind-pixels/`。Booking 位移和维基固定目录的原帧见 `extreme-qa.z8lpi7/evidence/`。§6.7 的零红验收仍待完成。

```bash
corpus="$HOME/.cache/msnip-memtest/longshot-corpus"
out=$(mktemp -d)
swift run MSnipTests
swift run -c release Replay --self-test
swift run -c release Replay "$corpus" --compare --expect-cases 126 --report "$out/corpus.json"
python3 scripts/longshot-replay/compare-historical.py "$corpus/baseline.txt" "$out/corpus.json"
```

### 重构前的一句话现状

长截图的拼接逻辑经过多轮补丁，靠合成场景单测（约 1730 项断言）都能通过，但在真实网页和真实应用里仍有不少错：
- 往上滚到页顶再往下越过起点会重复或丢一大段；
- 矮选区在有吸顶栏或侧栏的网页上跟不上；
- 一帧滚得超过能重叠的范围时会硬接，接错也不提示。

用户已经同意按「先建安全网，再分三步重构」推进。**第一步（安全网）已完成**，本文记录：
- 安全网的用法；
- 重构前的基线；
- 已查清的根因；
- 接下来的重构方案。

用户的要求是：**长截图无论任何情况都不能出错**。截不全可以，但要明确提示；不能悄悄接错。

---

## 1. 必须遵守的规则

来自 `AGENTS.md` 和用户的长期要求，违反过的都被用户纠正过。

**交流与提交**
- 回复用户一律用简体中文，包括进度说明。
- 不要自行 commit 或 push，用户明确要求才提交。
  - 提交信息结尾加 `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`。
  - 永远不要提交 `site/`、`wrangler.jsonc`、`site-worker.js` 和 `.gitignore` 的改动。
- 提交说明和发版说明里写「Apple 芯片」，不写「M1–M4」之类的芯片系列。

**每次改动之后**
- 跑 `bash scripts/install.sh --rebuild`，安装到 `/Applications/MSnip.app`。
- 行为或文件有变化时同步更新 `AGENTS.md` 里对应的条目。长截图相关的在 `ScrollFrameDigest.swift` 到 `ScrollBidirectionalStitcher.swift` 那几条。

**代码约束**
- 单个 `.swift` 文件不超过 800 行。
- 零第三方依赖。
- 注释用中文。
- 界面文案走 `L()`，并在 `Resources/en.lproj/Localizable.strings` 补英文。
- 日志只记事件，不记内容。
- arm64 包体积上限 3.6 MB（3686 KB）。当前 3628 KB，只剩约 58 KB，新增代码要看 `bash scripts/bundle.sh` 输出的总大小。

**调试**
- 不要往仓库代码里加调试用的环境变量钩子，用户明确拒绝过。
- 要加打印，就把 `Sources/MSnipCore` 拷到临时目录的独立 Swift 包里改（做法见 §3.6）。

**真实应用实测**
- 会动鼠标、切前台应用，只在用户闲置时跑（脚本会检查）。
- 跑之前备份截图历史 `~/Library/Caches/top.xy.msnip/History`（最多 15 条，测试截图会把用户的挤掉）和剪贴板，跑完恢复。恢复历史要先退出 MSnip，见 §3.4。
- 不要截用户的私人内容，比如微信聊天、x.com 时间线。
- 网页一律用自己启动的 Chrome（临时配置目录）。
  - 不要用 ego-browser，除非用户点名。
  - 不要通过 AppleScript 控制用户的 Chrome 或 Safari，会弹「控制」授权框。

**其他**
- 测试素材（网页截图帧）不进仓库，放在 `~/.cache/msnip-memtest/`。
- 永远不要 `brew uninstall --zap` msnip，会清掉用户真实的配置和 API Key。

---

## 2. 当前代码

### 2.1 仓库状态

HEAD 是 `ee9cdea`，之后有一大批未提交的长截图改动，这些就是本轮重构的起点：
- 侧栏处理（issue #38）；
- 网页动效（毛玻璃顶栏、悬浮按钮、视频、Cookie 框）；
- 矮选区借上下文对齐；
- 对应的测试。

用 `git status` 查看：
- 改动了：`ScrollStitcher.swift`、`ScrollFrameDigest.swift`、`ScrollOverlapVerifier.swift`、`ScrollBidirectionalStitcher.swift`、`LongShotSession.swift`、`LongShotViews.swift`、`OverlaySession.swift`、`ScrollRealWorldTests.swift`、`main.swift`、`AGENTS.md`、`Package.swift`。
- 新增了：`ScrollContextBand.swift`、`ScrollFloatingOverlays.swift`、`ScrollSidePanels.swift`、`ScrollContextBandTests.swift`、`ScrollPageEffectsTests.swift`。

`swift run MSnipTests` 全部通过，约 10 秒。`Package.swift` 让调试构建也优化编译 MSnipCore；不优化时要两分多钟。

### 2.2 数据流

```
LongShotSession（应用层，Sources/MSnip/Overlay/LongShotSession.swift）
  │  SCStream 局部采集：无损 BGRA、36fps、队列深度 4
  │  采集范围 = 选区；选区矮于 400 点时在所在窗口里上下扩到 400 点（contextRect）
  ▼
ScrollContextStitcher（ScrollContextBand.swift，拼接入口）
  │  矮选区：先按选区拼，同时逐行核对上下文哪些行跟着选区走；
  │  找到就用这几行从起点帧重拼（setContextTrim 只在输出时裁掉多出的行），
  │  三步内找不到或选区已接上内容，就一直只用选区
  ▼
BidirectionalScrollStitcher（ScrollBidirectionalStitcher.swift）
  │  两个 ScrollStitcher：main 接起点往下，head（reversed=true，每帧上下翻转后拼）接起点往上；
  │  每帧由视口所在那一边拼，另一边只同步位置（observeOppositeView），越过起点时换边；
  │  结束时 head 翻正，去掉和起点帧重叠的部分，接在 main 前面
  ▼
ScrollStitcher（ScrollStitcher.swift，688 行，单方向状态机）
     每帧：ScrollFrameDigest 行特征 → 和锚点 / 待定帧对齐（ScrollOverlapVerifier）
     → 回看已截内容（ScrollRevisitIndex）→ 追加条带到 ScrollStripCanvas
     → 侧栏（ScrollSidePanels）、悬浮物补丁（ScrollFloatingOverlays）
```

### 2.3 模块一览（行数为当前值）

| 文件 | 行数 | 作用 | 重构时 |
|---|---|---|---|
| `ScrollFrameDigest.swift` | 770 | 每行特征（`ScrollRowSig`：整行亮度与边缘强度 grad，以及 16 个水平分区各自的亮度、色度、边缘能量）、固定栏 / 滚动条检测、接缝选择、条带画布 `ScrollStripCanvas` | 行特征保留；画布要换成页面坐标 |
| `ScrollOverlapVerifier.swift` | 488 | 两帧位移搜索 `matchDisplacement`、整体核对、分格稳健核对 `robustMatch`（容忍浮层、视频，靠惯性 `expectedDy` 区分视差） | 保留 |
| `ScrollRevisitIndex.swift` | 116 | 按行特征在已截内容里找当前帧的位置（回看） | 保留，改用页面坐标 |
| `ScrollStitcher.swift` | 688 | 单方向状态机：锚点 / 待定帧（关键帧步长）、视口跟踪 `ViewTrack`、跟丢后的推算（`realignedJump`、`inferredBlankJump`、`applySelfResync` 首尾相接）、撤回栈、橡皮筋回弹 | **重写的主体** |
| `ScrollBidirectionalStitcher.swift` | 304 | 正反两个拼接器的调度、换边、合并、实时预览 | 取消翻转的反向拼接器，预览接口保留 |
| `ScrollContextBand.swift` | 219 | 矮选区上下文：逐行分类（跟着走 / 中性 / 不动或对不上 / 未核对）、按段判「原地不动」、合并后重拼 | 分类改成按列掩码；上下文尽量用满窗口 |
| `ScrollSidePanels.swift` | 370 | 固定 / 自滚动侧栏的识别（连续两步）、只保留一份并按列众数补色 | 识别保留，并入统一掩码 |
| `ScrollFloatingOverlays.swift` | 259 | 回到顶部按钮之类悬浮物的识别和补丁 | 识别保留，并入统一掩码 |
| `LongShotSession.swift` | 377 | 应用层会话、自动滚动 `AutoScroller`、状态提示 | 接口不变；跟丢的提示要更明确 |
| `LongShotViews.swift` | 584 | 取景框、预览面板、操作栏 | 基本不动 |

应用层用到的拼接器接口（重构后要保持，或同步改 `LongShotSession`）：
- 设置与控制：`setSelection(rows:)`、`ingest(frame:) -> StepResult`、`reset(axis:)`、`undoLastAppend()`、`finishAndRender()`、`renderPreview(crossPx:longPx:)`。
- 只读属性：`axis`、`totalHeightPx`、`outputSizePx`、`canUndoAppend`、`prependedLengthPx`、`contextRows`。

`StepResult` 有这几种：`.initialized`、`.unchanged`、`.scrolledBackward`、`.appended`、`.mismatchLostOverlap`、`.lostWhileScrollingBack`、`.reachedHeightLimit`。

应用层收到 `.mismatchLostOverlap` 或 `.lostWhileScrollingBack` 时会停掉自动滚动，并提示「⚠ 跨屏略快：往回滚可对齐，继续滚动自动续接」。**但拼接器之后会推算位置硬接上**（见 §5.3），所以提示了也可能已经接错。

### 2.4 `ScrollStitcher.ingest` 现在的判定顺序

便于理解为什么难改：
1. 和最新帧逐行完全相同 → 不变（顺带刷新尾段）。
2. 双向模式且在起点附近：和首帧对一次，判断是否越过起点换边。
3. 在预测位置附近回看已截内容（`revisitIndex.previousOffset(near: predicted)`）→ 回看。
4. 上半屏静止、下半屏变化 → 刷新尾段（图标淡出、滚动条淡出）。
5. 和锚点对齐（`localMatch`）→ 往前接、往回滚或不变；勉强对上时再和待定帧比（`bridgeMatch`）。
6. 和待定帧对齐 → 往前接。
7. 已跟丢：和跟丢那一帧对齐（resync）。对上且在往下滚时，按惯性估计跳了多远，依次尝试：
   - `realignedJump`；
   - `inferredBlankJump`（重叠部分全是空白时）；
   - 都不行就 `applySelfResync` 首尾相接（**这是盲接**）。
8. 在全部已截内容里再找一遍（应对按 Home 键之类的大跳）。
9. 都不行 → 标记跟丢，返回 `.mismatchLostOverlap`；如果跟丢前在往上滚，返回 `.lostWhileScrollingBack`。

这些分支互相牵连：位置跟踪散在 `ViewTrack` 的 7 个字段里；正反两个拼接器各有一份，由双向拼接器来回同步。这是重构要解决的核心问题。

---

## 3. 安全网：测试基础设施

所有东西都在 `~/.cache/msnip-memtest/` 下：
- 网页帧素材库 `longshot-corpus/`，约 3 GB；
- 真实应用实测 `longshot-e2e/`，约 33 MB。

### 3.1 仓库内单测

```bash
swift run MSnipTests        # 全部，约 10 秒
```

长截图相关的测试套件：
- `ScrollStitcherTests`、`ScrollResyncTests`；
- `ScrollRealWorldTests`：整页按真实滚动轨迹切帧，结果须逐像素一致；
- `ScrollPageEffectsTests`：网页动效；
- `ScrollContextBandTests`：矮选区上下文。

这些都是合成场景，单测全过不代表真实场景没问题（这次基线就是证据）。

### 3.2 真实网页回放（主要的回归基准）

**素材**：`~/.cache/msnip-memtest/longshot-corpus/<名称>/<轨迹>/fNNN.png` 加上 `meta.json`。
- 15 个真实网站：wikipedia、mdn、github-readme、github-releases、hackernews、python-docs、nature、apple、react、tailwind、sspai、ruanyifeng、vercel、booking、figma。
  - stackoverflow 采集失败。
  - ruanyifeng 采集不完整，它的滚动区域很矮，结果参考价值低。
- 视口 1200×800，默认 2x。wikipedia、hackernews、sspai 另有 1x 版（`-1x` 后缀）。
- 3 个刻度页（见 §3.3）：`ruler-fx`（2x）、`ruler-fx-1x`、`ruler-plain-1x`。
- 每个素材 3 条轨迹，按名称固定随机种子：
  - `gentle`：从 0 轻扫到 3000，每次初速 70–150 px/帧，衰减 0.85。
  - `fast`：从 0 快甩到 6000，初速 250–520，衰减 0.78。
  - `updown`：从 0.45 × min(页高, 4000) 开始，往上一直滚到 0，再往下滚到起点 + 2500。初速 120–320，衰减 0.8。
- `meta.json` 的字段：`{name, url, traj, dpr, viewport, scroller, region{topPx, heightPx}, frames[{file, scrollY, offsetPx}]}`。其中 `offsetPx` 是这一帧的真实滚动位置（设备像素），也就是标准答案。

**采集新网站**：用自己启动的无界面 Chrome，通过 CDP 控制，不碰用户的浏览器。
```bash
cd ~/.cache/msnip-memtest/longshot-corpus
node capture.mjs <名称> <网址> [--dpr 2] [--w 1200] [--h 800] [--only gentle,fast,updown]
./capture-all.sh      # 按 sites.txt 批量采集，已有的跳过
```

**回放**使用仓库内的 `Replay`。它直接走 App 的 `ScrollContextStitcher` 入口，取景计算共用 `ScrollContextGeometry.plan`。重构前的外部 harness 仍可用于复现 §4 的历史结果。

```bash
swift run -c release Replay "$HOME/.cache/msnip-memtest/longshot-corpus" --compare --filter wikipedia/fast --mode full,short
```

- `full` 取整个滚动区域。
- `short` 取区域正中央 120 点高的选区。在窗口里可用空间足够时，常规上下文取窗口高度的 80%（至少 400 点），上下可多采到合计半个选区高度，总计最多 1000 点。最终使用的上下文范围还要经原帧核对。报告的 `feed`、`selection`、`contextRows` 都以像素计。
- `--compare`：和 `golden/<名称>/<轨迹>/<模式>.png` 逐行比，输出「与基准一致」或「基准不同: N 行 …」。重构前的基准长图已存，**不要随手 `--save-golden` 覆盖**。
- `--dump`：把某个用例的长图写到 `longshot-corpus/dump.png`。
- 全量 126 个用例约 7 分钟，很吃 CPU，不要和真实应用实测同时跑。

**判定方法（oracle）**：
- 长图高度应为「最大偏移 − 最小偏移 + 选区高」。
- 长图第 r 行对应整页第 p = 最小偏移 + 选区顶 + r 行。把这一行分成 24 个竖条，每条都要能在某一帧的对应位置（帧内第 p − offset_k 行）找到逐像素相同的内容。
- 一行里超过 6 条对不上算「错行」，即接错、重复或漏接。
- 1–6 条对不上算「合成行」：侧栏补色、悬浮物补丁这类合成内容，单独统计，不算错。

输出格式：
```
✅/❌ 名称 轨迹 模式 帧数 耗时 高度对|高度 实际≠应有 错行 N [起始行+长度 …] 合成行 N 丢N,丢回N
```
`丢` / `丢回` 是拼接器返回 `.mismatchLostOverlap` / `.lostWhileScrollingBack` 的次数。

**统计时的坑**：BSD awk 会把 ✅ 和 ❌ 当成相等的字符串，汇总请用 Python。

### 3.3 刻度页

文件是 `~/.cache/msnip-memtest/longshot-e2e/ruler.html`，有两种模式：
- `#plain`：只有文字。
- `#effects`：毛玻璃吸顶栏 52px、左侧吸顶目录 180px（top 64）、懒加载图片（进入视口 400ms 后才出图）、一直在动的画布、重复卡片列表、700px 大段留白、右下角悬浮「↑」按钮、底部固定 Cookie 栏 46px。

**刻度编码**：正文左侧留白里有一条 34px 宽的刻度尺。每个 CSS 像素行有 17 格、每格 2px：
- 两端各一格常黑标记；
- 中间 14 位高度；
- 1 位校验。

高度先经过可逆打散：`mix` 是「异或移位 + 奇数乘法」，解码端的 `unmix` 在 `tools.swift` 里。

读刻度用 `longshot-e2e/tools ruler 图.png [倍数]`，它会输出：
- 刻度列位置；
- 可读行数、页面高度范围；
- 每处跳变（「漏 N」或「重复 N」）。

这个刻度尺踩过两个坑，都已修好，别改回去：
1. 刻度尺放在吸顶侧栏外侧时，会被当成侧栏的一部分，只保留首帧那份，后面按列众数补成竖条纹。所以现在放在正文列里（1200 宽视口里 x=250）。
2. 不打散的二进制编码，最低位每行黑白交替。步长是偶数时这一列看起来「没动」，会被侧栏识别吞进去。这本身也是拼接器的一个小弱点，见 §5.5。

### 3.4 真实应用实测矩阵

本机的保护脚本随交付报告归档。省略末尾用例名会跑全部 24 项，也可传多个完整用例名。

```bash
qa="$HOME/.cache/msnip-memtest/longshot-reports/20261210-100905-o1fya48s/continuation.FAg3tSSV/desktop-fix.hzPldlWI"
python3 "$qa/protected-matrix.py" textedit-full-gentle
```

**用例** = 应用 × 选区 × 滚法：
- 应用：`textedit`（打开 `longdoc.txt`，每行有行号）、`terminal`（输出 600 行 `Line NNN: …`）、`chrome`（刻度页 `#effects`）。`safari` 只有过滤串以 `safari` 开头时才跑，因为要 AppleScript，会弹授权框，目前没跑过。
- 选区：`full`（整块 700 点高）、`short`（100 点高，会借上下文）。
- 滚法：`gentle`、`fast`、`updown`、`uptop`。
  - `updown`：先把页面滚到中间再开始截，往上滚一段再往下。
  - `uptop`：从中间开始，往上一直滚到页顶，再往下越过起点。

**流程**：
1. 窗口固定在屏幕 {300,80,1300,1000}。
2. 用 `msnip://long` 打开长截图，拖出选区。
3. 用合成滚轮事件滚动（带 `scrollCount=1`，Mos 会放行），回车完成。
4. 从剪贴板取图。

**核对**：
- 文本类：识别行号后用 `seg.py` 看行距是否连续。它取最长递增子序列去掉认错的行号，并跳过贴着上下边缘、被切掉一半的行。
- Chrome 读绝对刻度。矩阵日志里的「无跳变」只核对相邻可读行，连续的前半张、两段正确行号中间被抹掉的刻度都可能报绿。用本轮刚写出的 PNG 再跑 `swift run -c release Replay --desktop-1x chrome-full-uptop <实机PNG>`，其他用例换成各自的名字。此命令使用本节的 1× 屏、固定窗口、990 点宽选区、终端 15 px 行距与本地刻度页。三种应用均核对图高。Chrome 还固定从第 250 列解码并逐行查页内坐标，整块选区开头 20 行是吸顶栏，矮选区全高可读。

**结果**：追加到 `matrix-out/results.tsv`，长图和识别结果在 `matrix-out/<用例>.png/.txt`。 本轮 24 张首轮 PNG 已在复测前存入 `$qa/installed-images/`，逐项判定在 `$qa/desktop-check.json`。终端复测的 PNG 和判定在 `$qa/desktop-retest/`，其中 `checked.json` 是实机结果，`prefix-pixels.json` 记录两次导出逐像素对比，`reconstructed-tail.json` 是从复测图重建视口的离线结果。

**安全措施**：
- 每个用例开始前检查闲置时长。合成事件也会清零闲置时长，所以脚本会和自己上次操作的时间（`matrix-out/.last-event`）比较。发现有人在用电脑就以退出码 9 停止。
- Chrome 是用临时配置单独启动的实例，用完就杀掉并删除配置。
- 终端只按窗口编号关闭自己开的窗口。

保护脚本开始时检查桌面闲置和锁屏状态，备份历史与剪贴板，再按用例调用 `matrix.sh`。完成或中止后会恢复原历史，保留期间新增的非测试截图。只有剪贴板上仍是本轮测试图时才恢复原剪贴板。每一项的接缝判定和导出图高度都要核对，脚本退出码只表示流程是否走完。

### 3.5 原始帧录制与逐帧回放

真实应用里的问题，先录下 MSnip 实际看到的帧，再离线回放，比反复实测快得多：
```bash
# 录：在终端测试窗口里按同样的滚法滚，同时录下选区上下各多 150 点的区域（和矮选区借上下文时 MSnip 采的一样）
~/.cache/msnip-memtest/longshot-e2e/grabcase.sh fast 500 600 <输出目录>
# 回放：选区在帧里是 150..<250
cd ~/.cache/msnip-memtest/longshot-corpus/harness
OUT_PNG=out.png .build/release/ReplayFrames 150 250 $(ls <输出目录>/*.png | sort -V)
```
- 现成的一组：`~/.cache/msnip-memtest/longshot-e2e/frames/terminal-short-fast/`，101 帧，复现 §5.3 的问题。
- `grab x y w h 秒数 目录 [pid]`：通用录屏。给 pid 时排除这个进程的窗口，和长截图会话排除自己的取景框一样。它在回调里就复制帧，不占采集缓冲区。
- `grabcase.sh` 目前只支持终端。要录 Chrome，照着 `matrix.sh` 里 `open_app chrome` 的写法改。

### 3.6 其他工具

- `longshot-e2e/tools`（源码 `tools.swift`，改完用 `swiftc -O tools.swift -o tools` 编译）：
  - `scroll x y 次数 每次滚动量 间隔ms`：发合成滚轮事件；
  - `pbimage out.png`：取剪贴板图片；
  - `ocr img`：输出「行号 y 坐标」；
  - `ruler img [倍数]`。
- `~/.cache/msnip-memtest/drive`：
  - `front`：当前前台应用。不太可靠，以 System Events 为准。
  - `wins <pid>`：列出窗口层级。截图覆盖层是 2147483628。
  - `drag x1 y1 x2 y2`、`key <pid> ret`：鼠标拖动和按键。
  - `pbsave` / `pbrestore`：备份和恢复剪贴板。
- 加调试打印的方法：仿照 `longshot-corpus/harness` 建一个独立 Swift 包，把 `Sources/MSnipCore` **复制**过去（不要用符号链接），在副本里加 `print`。
  - 之前这类副本放在任务临时目录里，任务结束会被清掉，需要时重建。

---

## 4. 基线（2026-12-10，重构前）

### 4.1 网页回放：46/126 通过

| 选区 / 滚法 | 轻扫 | 快甩 | 来回滚（滚到页顶再往下越过起点） |
|---|---|---|---|
| 整块 | 14/21 | 10/21 | 7/21 |
| 矮选区 | 9/21 | 0/21 | 6/21 |

矮选区快甩的 21 个里，有 20 个每帧步长超过了上下文的 400 行，物理上不可能对齐。这类用例的正确行为是停下并提示，不是接对，回放判定要相应调整（见 §6.1）。

| 素材 | 整块·轻扫 | 整块·快甩 | 整块·来回 | 矮选区·轻扫 | 矮选区·快甩 | 矮选区·来回 |
|---|---|---|---|---|---|---|
| apple | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ |
| booking | ✗ | ✗ | ✓ | ✗ | ✗ | ✓ |
| figma | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ |
| github-readme | ✓ | ✓ | ✓ | ✓ | ✗ | ✓ |
| github-releases | ✓ | ✓ | ✗ | ✓ | ✗ | ✗ |
| hackernews | ✓ | ✓ | ✓ | ✓ | ✗ | ✓ |
| hackernews-1x | ✓ | ✓ | ✓ | ✓ | ✗ | ✓ |
| mdn | ✗ | ✗ | ✗ | ✓ | ✗ | ✗ |
| nature | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ |
| python-docs | ✓ | ✓ | ✗ | ✗ | ✗ | ✗ |
| react | ✓ | ✗ | ✗ | ✗ | ✗ | ✗ |
| ruanyifeng | ✓ | ✓ | ✓ | ✗ | ✗ | ✗ |
| ruler-fx | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ |
| ruler-fx-1x | ✓ | ✗ | ✗ | ✓ | ✗ | ✗ |
| ruler-plain-1x | ✓ | ✓ | ✓ | ✓ | ✗ | ✓ |
| sspai | ✓ | ✗ | ✗ | ✗ | ✗ | ✗ |
| sspai-1x | ✓ | ✗ | ✗ | ✗ | ✗ | ✗ |
| tailwind | ✗ | ✓ | ✗ | ✗ | ✗ | ✗ |
| vercel | ✓ | ✓ | ✓ | ✓ | ✗ | ✓ |
| wikipedia | ✓ | ✗ | ✗ | ✗ | ✗ | ✗ |
| wikipedia-1x | ✓ | ✓ | ✗ | ✓ | ✗ | ✗ |

完整明细在 `~/.cache/msnip-memtest/longshot-corpus/baseline.txt`。

回放判定已经和刻度尺交叉验证过，两者结论一致。比如 `ruler-fx-1x` 来回滚：回放判错行，刻度尺读出在越过起点处「重复 1795」。

### 4.2 真实应用（MSnip 1.2.7 + 未提交改动，1x 屏）

| 用例 | 结果 |
|---|---|
| 文本编辑：整块 / 矮选区 × 全部滚法 | 全部通过 |
| 终端：整块 × 全部滚法 | 全部通过 |
| 终端：矮选区 × 轻扫、来回滚 | 通过 |
| 终端：矮选区 × 快甩 | **3 次都失败**，每次丢约 53 像素（3–4 行），见 §5.3 |
| Chrome 刻度页：整块 × 轻扫、来回滚 | 通过 |
| Chrome 刻度页：整块 × 快甩 | 4 次里 1 次失败：在 700px 大段留白处重复 550 像素 |
| Chrome 刻度页：整块 × 滚到页顶再往下 | **失败**：越过起点处重复 1240 像素 |
| Chrome 刻度页：矮选区 × 全部滚法 | **全部失败**：上下文没生效，只靠 100 点高的选区，漏或重复几十到几百像素 |

---

## 5. 已查清的根因

### 5.1 往上滚到页顶、再往下越过起点（双向拼接）

- **现象**：
  - 维基、MDN、GitHub 发布页的整块来回滚，长图只有 5200 像素（应有 10200），起点以下的内容整段没接上。
  - `ruler-fx-1x`、sspai、nature、figma 等则是把往回走过的那段又接了一遍（重复 1795 像素之类）。
  - 真实 Chrome 复现：重复 1240 像素。
  - 文本编辑和终端用同样的滚法没问题。出问题的都是有吸顶栏、吸顶侧栏的网页。
- **相关代码**：
  - `ScrollBidirectionalStitcher.ingest` 的换边逻辑（124–138 行），依赖 `viewTracking.top < 0` 和 `lostGoingBack`；
  - 反向拼接器每帧翻转后跑同一套逻辑；
  - 侧栏在双向模式里锚在起点帧。
- **还没逐帧定位**具体是哪一步判错。可以用 `Replay . --filter wikipedia --mode full` 加 `--dump wikipedia/updown/full` 复现，在复制的核心库里加打印。
- 但这类问题在页面坐标方案里会整体消失，因为不再有两个拼接器和换边。建议直接按 §6 重构，用这些用例验收。

### 5.2 矮选区在有吸顶栏或侧栏的网页上，上下文不生效

- **现象**：
  - Chrome 矮选区三种滚法的日志里，都没有 `Long screenshot context: …` 这一行（只有生效时才写），说明一直只用 100 点高的选区。
  - 文本编辑和终端会正常写这一行，比如「400 rows around a 100-row selection」。
  - 网页回放里，维基等有侧栏的页面矮选区普遍失败。
- **原因**：
  - `ScrollContextBand.classify` 按整行判断「这一行是否跟着选区一起滚」。
  - 侧栏那几列原地不动、正文那几列在动，整行既不算跟着走也不算不动，被判为对不上（contrary 或 unverified）。上下文因此在选区边缘就被截断。
  - 三步内找不到上下文时 `settle()`，之后一直只用选区。
- 只靠 100 点高的选区，一帧滚过 100 点以上就接不上，随后触发 §5.3 的盲接。

### 5.3 跟丢后硬接（盲接）

这一条有逐帧证据：素材 `longshot-e2e/frames/terminal-short-fast/`。

用识字逐帧读出的真实滚动位置：

| 帧 | 真实位置 | 步长 |
|---|---|---|
| 0–19 | −198 | 0 |
| 20 | 252 | **450** |
| 21–31 | 每帧 +225 | 225 |
| 32 | 3178 | **450** |
| 33 | 3178 | 0 |
| 34 | 3628 | **450** |
| 35 起 | 每帧 +225 | 225 |

- **原因链**：
  - 终端按整行跳着滚，每个滚动事件 225 像素（15 行）。
  - 两个事件偶尔落进同一帧，一帧就跳 450 像素。
  - 上下文只有 397 行，相邻两帧完全没有重叠，物理上不可能对齐。
  - 跟丢后拼接器按惯性估计步长：`estimatedLostStep` 取前后步长的几何平均，225。实际是 450，估计偏差超出 `realignedJump` 的容差。重叠处也不是空白，`inferredBlankJump` 用不上。
  - 最后走 `applySelfResync`：首尾相接，相当于假设正好跳了一整帧（397）。少掉的 450 − 397 = 53 像素，和实测每次丢 51–57 像素一致。
  - 第 32–34 帧连着两次跳 450，回放里这一段丢了 503 像素。
- **结论**：
  - 现在的设计会在没有任何证据时猜一个位置接上，接错了也只在状态栏闪一下「跨屏略快」。
  - 网页回放的矮选区快甩全军覆没，也是同一个原因：每步超过 400 行，全靠猜。
  - 整块选区快甩偶发的「大段留白处重复 550」也属于这一类：`inferredBlankJump` 估错。

### 5.4 动态页面

- booking：灰色占位块滚动中途变成内容，后来又弹出整页变暗的登录框。长图里整段重复。
- apple、figma、nature：动画、轮播、视频较多，三种滚法几乎全错。
- 这类问题部分属于「迟到内容」（capcap 的做法：已接上的行后来变了，就用最新的干净版本刷新），部分属于整页被遮罩（应该暂停并提示）。

### 5.5 小问题

- 侧栏识别会把正好和滚动步长同周期的竖条纹（隔行变化的列）当成原地不动，吞进侧栏，按列众数补色。真实页面里少见，比如点状竖线，影响也小。修法：要求侧栏列在两个奇偶不同的步长下都不动。

---

## 6. 重构方案

### 原则

1. **不猜**：没有对齐证据的帧不写进长图。
   - 截不全可以，但必须明确提示，并在用户往回滚、重新对上后自动继续。
   - 唯一允许的近似是「两帧之间只隔着空白」：候选位移范围内，两边重叠部分全是空白，选哪个都只影响空白长度，不会错内容。
2. **统一页面坐标**：
   - 起点帧顶边为页面第 0 行，每帧求出它的页面位置 `pageTop`，往上滚是负数。
   - 长图按页面行存储，上下两个方向是同一套逻辑。
   - 取消「每帧翻转后用反向拼接器拼」和换边。
3. **统一掩码**：吸顶栏（行）、侧栏（列）、悬浮物（矩形）、浮层滚动条（右缘列）统一成一份「不跟着正文走」的区域。对齐、上下文判定、写入长图都用同一份。
4. **保留已经可靠的部分**：
   - 行特征 `ScrollFrameDigest`；
   - 对齐与稳健核对 `ScrollOverlapVerifier`；
   - 回看索引 `ScrollRevisitIndex`；
   - 侧栏、悬浮物、上下文的识别算法。

### 6.1 第 0 步：调整回放判定（半天以内）

1. Replay 的结果分三档：
   - ✅ 完全正确；
   - 🟡 诚实缺失：没有错行，比应有的短，且拼接器报告过跟丢；
   - ❌ 有错行。
   目标是消灭 ❌。🟡 只允许出现在步长确实超出可重叠范围的用例里，回放可以按 `meta.json` 的偏移算出每步是否可能对齐。
2. 把 §5.3 的终端帧和一个网页「滚到页顶再往下」的用例，按 `ScrollRealWorldTests` 的方式做成仓库内单测：小尺寸、快，只保留旧代码会失败的。

### 6.2 第 1 步：位置跟踪器，不再盲接

新建 `ScrollViewTracker`（可以从 `ScrollStitcher` 的 `ViewTrack` 和 `ingest` 里拆出来），三个状态：

| 状态 | 含义 | 行为 |
|---|---|---|
| 已锁定 | 当前帧的页面位置有对齐证据 | 正常写入长图 |
| 不确定 | 对上了但有多个说得通的位移，或核对勉强 | 不写入，暂存帧；后续帧消除歧义后补写 |
| 跟丢 | 和已知内容都没有重叠 | 不写入，返回明确的跟丢结果，应用层提示「滚得太快，往回滚一点就能接上」 |

- 从跟丢恢复，只能通过：
  - 和最后锁定的帧对齐；
  - 或在已截内容里认出当前位置（回看索引）。
  恢复后，暂存帧里能和它串起来的一并补写。
- 删除 `applySelfResync`（首尾相接）。
- `realignedJump` 只在核对结果足够准时才用（不只是「离估计近」）。
- `inferredBlankJump` 只在「候选范围内重叠部分两边都是空白」时用，符合原则 1 的例外。
- 自动滚动跟丢时：自动往回滚一小段，再降速继续。可选，但能显著改善体验。
- **验收**：
  - 终端帧回放不再丢那 53 像素，改为跟丢停在原处；
  - 回放里所有「每步都在可重叠范围内」的用例不能比基线差；
  - 矮选区快甩全部从 ❌ 变成 🟡。

### 6.3 第 2 步：页面坐标画布，取消反向拼接器

- 新的画布 `ScrollPageCanvas`：
  - 按页面行范围存条带，可以往上扩，也可以往下扩；
  - 每个页面行只从一个「最干净」的帧写入：不在掩码下、不在滚动条滑块下、不在悬浮物下；
  - 之后有更干净的版本时允许局部刷新（为第 4 步铺路）。
- 吸顶栏只留一份：顶栏取页面最上端那一帧的，底栏取页面最下端那一帧的，和现在一样。
- `BidirectionalScrollStitcher` 变成薄壳或删除，保留：
  - 实时预览（按固定宽度只渲染当前画面附近一段，给出定位框）；
  - `setContextTrim`；
  - 撤回（按追加顺序记录每次扩展了哪一端、多少行）。
- 去掉 `ScrollStitcher(reversed:)` 和 `flippedVertically`。横向长截图仍先把帧旋转 90°。
- 回看索引、侧栏锚定（目前双向时锚在起点帧）都改用页面坐标。
- **验收**：
  - 网页回放的「来回滚」全部 ✅，或在确实跟丢的地方 🟡；
  - 真实 Chrome 的 `chrome-full-uptop` 通过；
  - 单测全部通过。少数测试断言了旧实现的内部行为，比如反向拼接器的条带，可以改，但要在汇报里说明。

### 6.4 第 3 步：统一掩码，修矮选区上下文

- 新建 `ScrollStaticMask`，会话级，随帧更新：
  - 顶栏 / 底栏行（现在的 `lockedTopFixed` / `lockedBottomFixed`、`unfollowedTop`）；
  - 侧栏列（`ScrollSidePanels.locked`）；
  - 悬浮物矩形（`ScrollFloatingOverlays`）；
  - 右缘滚动条列。
- `ScrollContextBand.classify` 只看正文那几列：排除侧栏列，以及在两帧里原地不动、有字的列段。这样有吸顶侧栏的网页也能借到上下文。
- 上下文尽量用满窗口高度，比如窗口内容区的 80%，上限约 1000 点，不再固定 400 点。终端一帧跳 450 像素的情况就有重叠了。
  - 要量每帧耗时：行特征计算和高度成正比。
- 侧栏识别加周期保护（§5.5）。
- **验收**：
  - 真实 Chrome 的矮选区轻扫、来回滚通过，快甩至少不出错；
  - 网页回放的矮选区轻扫、来回滚和整块选区一样好；
  - 终端矮选区快甩通过。

### 6.5 第 4 步（可选）：迟到内容和整页遮罩

- 懒加载图片、占位块：已写入的页面行在之后的已锁定帧里变了，而且新内容「更完整」时（例如原来是纯色占位），用新内容刷新。参考 capcap。
- 整页被遮罩（登录框、Cookie 墙）：大部分行同时变暗或被挡住时暂停写入，并提示先关掉弹窗。

### 6.6 可以研究但不急的

- 用辅助功能接口读滚动位置：选区下的 `AXScrollArea` 和它的滚动条值。原生应用（文本编辑、访达、Xcode）能直接拿到真实位置，可以用来核验或打破歧义。
- 自动滚动是最稳的路径：步长可控，不会跟丢。可以在跟丢提示里引导用户用自动滚动。

### 6.7 每一步的完成标准

1. `swift run MSnipTests` 全部通过。
2. 网页回放：`Replay . --compare` 加判定，没有 ❌，汇报 🟡 的数量和原因；和基准不同的用例要能说清是变好了。
3. 真实应用矩阵：文本编辑、终端、Chrome 全部用例。先检查闲置，前后备份并恢复历史和剪贴板。结果记入 `results.tsv`。
4. `bash scripts/bundle.sh`：arm64 ≤ 3.6 MB。
5. `bash scripts/install.sh --rebuild`。
6. 更新 `AGENTS.md`，单文件不超过 800 行。
7. 用中文向用户汇报：改了什么、基线对比、还剩什么问题。不要自行提交。

---

## 7. 踩过的坑

| 坑 | 说明 |
|---|---|
| 系统采集帧占着缓冲区 | `VTCreateCGImageFromCVPixelBuffer` 得到的图直接引用采集缓冲区，队列深度只有 4。要留到回调之后的帧必须复制（`ScrollStripCanvas.detachCopy`），否则系统停止出帧，表现为突然重复或跳一段。 |
| 「原地不动」要按整段判断 | 行距固定的文本、等高列表滚过接近整数行时，单独一行（行缝、抗锯齿边、分隔线）会恰好落在两帧同一位置。至少要一整段连续没变、里面有几行字迹清楚的行，才算不动。 |
| 合成滚轮事件 | 要带 `scrollWheelEventScrollCount = 1`，否则开了「反转方向」的 Mos 会把它翻转并放大。 |
| 合成事件清零闲置时长 | 判断用户是否在用电脑时，要扣除脚本自己操作的时间。 |
| AppleScript 控制浏览器 | 会弹 TCC 授权框，连接还可能报 -609。改用单独启动的 Chrome 实例。 |
| `drive front` | 偶尔误报 MSnip 在前台，以 System Events 为准。 |
| 识字的边缘行 | 贴着图片上下边缘、被切掉一半的行，识别位置会偏几像素，核对时要排除。 |
| 裁图 | `sips -c` 的偏移不可靠，用 `ffmpeg -vf crop=w:h:x:y`。 |
| zsh | `set --` 不会按空格拆分参数，写脚本用 bash。 |
| awk 和 emoji | BSD awk 认为 ✅ 等于 ❌。 |
| 刻度尺 | 必须放在正文列里，编码必须打散（§3.3）。 |
| 测试截图挤掉用户历史 | 历史最多 15 条；恢复要先退出 MSnip，再整目录替换。 |
| 单测速度 | `Package.swift` 让调试构建也优化编译 MSnipCore；不优化时一帧 320×260 要约 60ms。新场景要小、要快，只保留旧代码会失败的。 |
| 参考项目 | macshot 是 GPL，只能借鉴思路，不能抄代码；capcap / ScrollSnap 是 MIT。 |

---

## 8. 路径索引

| 东西 | 位置 |
|---|---|
| 网页帧素材、采集脚本 | `~/.cache/msnip-memtest/longshot-corpus/`（`capture.mjs`、`capture-all.sh`、`sites.txt`） |
| 回放工具 | 仓库内 `scripts/longshot-replay/`（`swift build -c release --product Replay`）。历史 harness 与 `ReplayFrames` 保存在 `~/.cache/msnip-memtest/longshot-corpus/harness/`。 |
| 基准长图 / 基线明细 | `longshot-corpus/golden/`、`longshot-corpus/baseline.txt` |
| 刻度页 | `~/.cache/msnip-memtest/longshot-e2e/ruler.html` |
| 实测矩阵与结果 | `longshot-e2e/matrix.sh`、`longshot-e2e/matrix-out/results.tsv` |
| 原始帧录制 / 现成帧 | `longshot-e2e/grabcase.sh`、`grab`；`longshot-e2e/frames/terminal-short-fast/` |
| 辅助工具 | `longshot-e2e/tools`（源码 `tools.swift`）、`seg.py`、`~/.cache/msnip-memtest/drive` |
| MSnip 日志 | `~/Library/Logs/MSnip/msnip.log`（`Region stream start` 是采集尺寸，`Long screenshot context` 表示上下文已生效） |
| 截图历史 | `~/Library/Caches/top.xy.msnip/History` |

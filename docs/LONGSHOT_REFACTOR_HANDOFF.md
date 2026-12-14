# 长截图维护与复测

手动和自动滚动都用 `ScrollContextStitcher`。自动滚动只负责发送滚轮事件、等待稳定和调整步长，拼接器从收到的图像确认移动方向和距离。用户手动滚动时接管，沿用当前画布。

## 0. 容易误拼的原帧

- **外页静止、内嵌演示在动**。历史样本 `figma/updown` 从 f003 开始，f004 中卡片和标题能共同给出 532 px 的位移。固定外页，只移动卡片或连标题一起移动，整窗及 240 px 选区的成图都应保持首屏。用卡片外的笔画区分整页滚动和内嵌滚动。合成回归见 [ScrollInsetPanelTests](../Sources/MSnipTests/ScrollInsetPanelTests.swift)。
- **折返越过起点**。Chrome 在 1× 屏幕上用 700 点高的选区从中段回到页顶再往下滚。历史记录的 80 帧曾在页面第 2373 和 2643 行各丢失 17 行刻度，成图高度仍然正确。复测时要对照原帧逐行核对。保存了这批素材的机器可以运行 `Replay <素材目录> --filter native-chrome/updown/full`。
- **纯色留白**。从留白页中间单向滚向页端，两个视口间可能没有共同文字。详见 [S12](longshot/specs/S12-page-breaks.md)。检查时把图像两端分别对齐，只有纯色区间允许有少量行数差异。
- **记录位移与图像冲突**。`booking/fast` 的 f004 到 f005 记录为 684 px，原帧多列实测为 352 px。回放保存两种数值，正式判定仍按录制坐标计算，不用手工修改素材使其通过。

## 1. 从取景到导出

1. 选框在首次滚动或启动自动滚动前可以移动、缩放。[ScrollCapturePlan](../Sources/MSnipCore/ScrollCapturePlan.swift) 在同窗内沿滚动轴取景，区分采集范围、定位范围和实际选区。横向输入先旋转，导出时转回。
2. [ScrollContextStitcher](../Sources/MSnipCore/ScrollContextBand.swift) 处理闲置帧和选区外的上下文。候选帧必须独立拷贝，不能占住采集队列。固定目录和工具栏不能单独决定正文位置。
3. [ScrollViewTracker](../Sources/MSnipCore/ScrollViewTracker.swift) 核对相邻帧和历史位置。[BidirectionalScrollStitcher](../Sources/MSnipCore/ScrollBidirectionalStitcher.swift) 在实际写入端复核。回看已截内容时只更新位置，跨过端点才扩展同一张 [画布](../Sources/MSnipCore/ScrollPageCanvas.swift)。
4. 失步期间先保留已确认的长图。确认跳过了内容且另一段有独立的连续移动证据时，用两像素细线分段。后来拍到缺失内容时逐段重连。预览、导出和撤回共用端点及分段坐标。
5. 中途结束按选框裁切。[确认到头](longshot/specs/S10-context-at-page-ends.md) 后，在同一窗口内补齐与正文连续滚动的框外内容，排除静止栏和回弹底色。多栏应用推荐只选滚动区，固定侧栏可能重复。

## 2. MSnipCore 接口迁移

旧的单向 `ScrollStitcher` 已移除，直接使用该类型的调用方需要更新源码。

| 原调用 | 当前做法 |
|---|---|
| `ScrollStitcher()` | 已裁好的帧用 `BidirectionalScrollStitcher()`。需要和应用相同的取景及页端处理时用 `ScrollContextStitcher(capture: plan)`，传入整个 `plan.captureRect` 对应的帧。 |
| `ScrollStitcher.StepResult` | 使用 `ScrollStitchStepResult` 或拼接器的 `StepResult`。穷举分支要处理 `.refreshed`，仅重绘预览，不计作滚动进度。 |
| `renderPreviewImage(maxSidePx:)` | `renderPreview(crossPx:longPx:)` 返回可见窗口，`.image` 为预览图，`.viewStartPx` 为空表示当前视口尚未定位。 |
| `trimTail(pixels:)` | 没有直接替代。回退一次扩展用 `undoLastAppend()`，指定像素裁切可在导出后对原图执行。 |

`finishAndRender()` 结束当前会话并导出。非结束时读取整张图可使用 `BidirectionalScrollStitcher.renderFinalImage()`。固定栏高度和拼接器内部帧尺寸不再是公共状态，输出尺寸读 `outputSizePx`。

## 3. 离线复测

单测和判定器自测不需要网页素材。网页回放使用本机已录制的 PNG 和位移记录，素材和报告均在仓库外。每次运行使用新目录，避免覆盖原有证据。

```bash
swift run MSnipTests
swift run -c release Replay --self-test
corpus="$HOME/.cache/msnip-memtest/longshot-corpus"
holdout="$HOME/.cache/msnip-memtest/longshot-holdout"
out=$(mktemp -d)
swift run -c release Replay "$corpus" --compare --expect-cases 126 --report "$out/manual.json"
python3 scripts/longshot-replay/compare-historical.py "$corpus/baseline.txt" "$out/manual.json"
swift run -c release Replay "$corpus" --traj auto --expect-cases 30 --report "$out/auto.json"
swift run -c release Replay "$corpus" --traj tail --expect-cases 32 --report "$out/tail.json"
swift run -c release Replay "$holdout" --expect-cases 48 --report "$out/holdout.json"
swift run -c release Replay "$holdout" --traj auto --expect-cases 16 --report "$out/holdout-auto.json"
swift run -c release Replay "$corpus" --mode short-top,short-bottom --expect-cases 126 --report "$out/manual-edge.json"
swift run -c release Replay "$corpus" --traj tail --mode short-top,short-bottom --expect-cases 32 --report "$out/tail-edge.json"
swift run -c release Replay "$holdout" --mode short-top,short-bottom --expect-cases 48 --report "$out/holdout-edge.json"
```

八组共 458 例。按用例比较覆盖范围、越界、正文错行和刻度，固定元素重复另列。回放存在未通过用例时会返回非零状态，仍需检查报告是否齐全，并区分已有问题和本次新增问题。留出集只用于验收。自动轨迹来自预先录制的帧，不能验证实机滚轮发送、手动接管或自动回退。历史取舍见 [长截图推荐记录](longshot/RECOMMENDATIONS.md)。

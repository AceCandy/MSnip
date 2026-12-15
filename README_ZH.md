<div align="center">

<img src="docs/msnip-icon.png" width="112" alt="MSnip 图标">

# MSnip（麦截）

<sub>麦截，取「Mac 截图」的谐音</sub>

**约 3 MB 的纯原生 Swift 截图与翻译工具（零第三方依赖）**

**≈ Snipaste 的截图贴图 + Bob 的划词翻译 + 双向长截图、录屏标注与离线识字**

截图标注 · 桌面贴图 · 双向长截图 · 灵动岛避让暂存架 · GIF / MP4 录屏 · 离线 OCR / LaTeX · 原位与划词翻译<br/>
支持经典 / 磨砂 / macOS 26–27 原生液态玻璃 · 0% 静默 CPU · 截图默认不出本机 · 源码公开，个人免费

<p>
  <a href="https://github.com/xy-tuoren/MSnip/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/xy-tuoren/MSnip?style=flat-square&label=release&color=0C6EF3"></a>
  <a href="https://github.com/xy-tuoren/MSnip/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/xy-tuoren/MSnip/ci.yml?style=flat-square&label=CI"></a>
  <a href="https://github.com/xy-tuoren/MSnip/stargazers"><img alt="Stars" src="https://img.shields.io/github/stars/xy-tuoren/MSnip?style=flat-square&color=E3B341"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111827?style=flat-square&logo=apple&logoColor=white">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-native-F05138?style=flat-square&logo=swift&logoColor=white">
  <img alt="App size ~3 MB" src="https://img.shields.io/badge/app_size-~3_MB-6366F1?style=flat-square">
  <img alt="Idle CPU 0%" src="https://img.shields.io/badge/idle_CPU-0%25-0EA5E9?style=flat-square">
  <img alt="Zero dependencies" src="https://img.shields.io/badge/dependencies-0-10B981?style=flat-square">
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-PolyForm_Noncommercial-D97706?style=flat-square"></a>
  <a href="https://linux.do/"><img alt="LINUX DO" src="https://img.shields.io/badge/LINUX_DO-Community-1677FF?style=flat-square"></a>
</p>

[**🌐 官网**](https://msnip.online/) · [**⬇️ 快速安装**](#快速安装) · [功能对比](#和常见截图工具比较) · [操作实录](#操作实录) · [核心功能](#核心功能) · [常见问题](#常见问题) · [English](README.md)

</div>

<br/>

[![按 ⌥A 精准吸附代码与诊断面板，快速红框箭头标注、一键离线打码 API Key 与邮箱、原位离线翻译报错，复制后在终端按 ⌘V 直接贴出 PNG 文件路径](docs/showcase/hero.gif)](docs/showcase/README.md)

<p align="center"><sub>8 秒一镜到底：<code>⌥A</code> 精准吸附面板 → 快速框选加箭头 → 一键离线打码 API Key 与邮箱 → 原位离线翻译报错 → 复制后在终端按 <code>⌘V</code> 直接贴出 PNG 路径供 Claude Code / Codex 读取（聊天与文档里自动贴原图）。<a href="docs/showcase/README.md">查看完整操作实录</a></sub></p>

<a id="快速安装"></a>
## 快速安装

```bash
brew tap xy-tuoren/msnip https://github.com/xy-tuoren/MSnip
brew install --cask xy-tuoren/msnip/msnip
```

<sub>推荐方式：自动识别 Apple / Intel 芯片并免除首次打开隔离提示。需要手动下载压缩包可前往 <a href="https://github.com/xy-tuoren/MSnip/releases/latest">GitHub Releases</a>（完整安装与权限说明见 <a href="#安装">安装指南</a>）。</sub>

<a id="和常见截图工具比较"></a>
## 功能与性能对比

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/showcase/footprint-zh-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/showcase/footprint-zh-light.svg" />
  <img src="docs/showcase/footprint-zh-light.svg" width="100%" alt="MSnip 约 3 MB 体积对比、内部文件占比与常驻性能实测" />
</picture>

MSnip 没有引入第三方依赖，只调用 macOS 自带框架（AppKit、ScreenCaptureKit、Vision、VideoToolbox、Accelerate、Translation），不打包 Electron、Qt、ONNX 或 `ffmpeg`。arm64 版本解压后约 3 MB（Zip 约 2 MB）：绝大部分是裁剪后的可执行文件（约 96%），代码生成的图标约 40 KB，LZMA 压缩的英文译文表与繁体中文转换规则共约 45 KB，其余约 25 KB 是清单和签名。

编译时启用 `-Osize`、LLVM Outliner 和符号裁剪，本地打包与 CI 都会校验体积上限。刚启动时物理内存约 15 MB，日常截图后约 23 MB，CPU 0%，没有后台轮询；各项功能第一次使用时，macOS 会建立字体、图标和色彩缓存，用过各项功能后实测 51–62 MB，重复使用不再增长，0 泄漏（[实测数据](docs/MEMORY_ZH.md)）；截图、长截图和录屏结束后会立即释放全屏位图和临时缓存，设置、拼图、识字、公式与权限引导窗口关闭即销毁。离线的 Vision 识字、扫码和打码运行在按需启动的子进程里；识字时子进程占 50–140 MB（取决于识别区域大小），闲置 25 秒自动退出，全部还给系统；MP4 录屏走硬件 H.264，长 GIF 走 LZ4 磁盘暂存，录久了内存也不会跟着涨。

> 基础截图、标注和桌面贴图各家大多已支持，下表主要对比体积、内存和特色功能（整理自 2026 年 12 月官网与公开安装包，价格按原价，「—」表示未提及或不支持，如有出入欢迎[提 Issue](https://github.com/xy-tuoren/MSnip/issues)）。

| | macOS 自带 | Shottr | Snipaste | CleanShot X | PixPin | **MSnip** |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **价格** | 免费 | 免费 / $12 | 免费 / Pro $8.99 起 | $35（含 1 年更新） | 免费 / 会员 ¥80/年 | **个人免费** |
| **体积与技术栈** | 系统内置 | ~2–3 MB · Swift | ~37 MB · Qt | ~70 MB · Swift | ~280 MB · Qt / ONNX | **约 3 MB · 原生 Swift（0 依赖）** |
| **待机与识字内存** | 系统托管 | 系统 Vision | 内置模型 | 含云服务 · Vision | 内置 ONNX | **启动 15 MB · 截图后 23 MB · 0% CPU；重复使用不涨；识字 25s 退出还内存** |
| **滚动长截图** | — | ✓ | — | ✓ 纵 + 横 | ✓ | **✓ 纵 + 横（双向拼接）** |
| **录屏** | ✓ 视频 | — | — | ✓ 视频 + GIF | ✓ 视频 + GIF | **✓ H.264 MP4 + LZ4 GIF，边录边画与裁剪** |
| **文字识别（OCR）** | 用「预览」打开后可用 | ✓ | ✓ Pro | ✓ | ✓ | **✓ 离线，支持表格转 Markdown / 云与视觉模型** |
| **二维码 / 条码** | — | ✓ | — | — | ✓ | **✓ 同屏多码气泡 + Wi-Fi 密码提取** |
| **截图与划词翻译** | 用「预览」打开后可用 | — | — | — | ✓ 会员（截图） | **✓ 离线原位 / 双栏 / 划词 / 多引擎并行 / 回填** |
| **公式转 LaTeX** | — | — | — | — | ✓ 会员 | **✓ 离线基础 + 云与视觉模型** |
| **自动识别并打码** | — | — | — | — | ✓ | **✓ 本机离线一键打码** |
| **终端粘贴图片路径** | — | — | — | — | — | **✓** |

- **按需选择**：只需基础截图贴图选系统自带或 Snipaste；只需极简像素测量与标注选 Shottr；需要云空间与团队分享链接选 CleanShot X；需要跨 Windows 和 Mac 选 Snipaste 或 PixPin；如果你希望在一个约 3 MB 的原生应用里把截图贴图、水印、离线翻译、长截图、录屏裁剪、OCR / 扫码、公式识别、一键打码和终端贴图路径都解决掉，不装多余插件也不需要账号，MSnip 会比较顺手。

<a id="操作实录"></a>
## 操作实录

以下素材均为 MSnip 本机实录（取景自 [msnip.online](https://msnip.online/) 与虚构代码/配置）。[完整双语实录](docs/showcase/README.md) · [翻译素材包（7 段 MP4）](docs/showcase/outputs/translation-clips.zip?raw=true)

[使用教程](https://msnip.online/guides/) · [Mac 滚动长截图](https://msnip.online/guides/mac-scrolling-screenshot/) · [截图原位翻译](https://msnip.online/guides/mac-screenshot-translate/) · [在 Claude Code 或 Codex CLI 里粘贴截图](https://msnip.online/guides/claude-code-paste-image/)

### 常用效率功能

<table>
  <tr>
    <td width="50%" valign="top">
      <a id="一键打码"></a>
      <b>本机一键隐私打码</b><br/>
      <sub>框选 <code>cat .env</code> 输出一键打码，密钥、邮箱、手机号和卡号都在本机自动遮住，变量名依然清晰，<code>⌘Z</code> 可撤回。</sub><br/><br/>
      <a href="docs/showcase/stills/redaction.png"><img src="docs/showcase/stills/redaction.png" width="100%" alt="终端 .env 输出中的 API Key、邮箱和手机号已被马赛克遮住"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="多码识别与水印"></a>
      <b>多码识别与快捷水印</b><br/>
      <sub>框选命中多张二维码时，每张码上方各弹出一个小气泡，可直接打开链接或复制 Wi-Fi 密码；右侧三个按钮可顺手加圆角和水印。</sub><br/><br/>
      <a href="docs/showcase/stills/multi-qr-watermark.png"><img src="docs/showcase/stills/multi-qr-watermark.png" width="100%" alt="同屏识别两张二维码并在每张码上方浮出独立小气泡，右侧开启圆角与平铺水印"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="表格识字"></a>
      <b>表格识字转 Markdown</b><br/>
      <sub>框住表格按 <code>T</code> 离线识别，点左下角「复制表格」按原行列结构粘贴为 Markdown 或 TSV。</sub><br/><br/>
      <a href="docs/showcase/table-ocr.gif"><img src="docs/showcase/table-ocr.gif" width="100%" alt="框选快捷键表格按 T 离线识字，结果窗左下角提供一键复制 Markdown 表格按钮"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="公式识别"></a>
      <b>公式识别转 LaTeX</b><br/>
      <sub>框选公式按 <code>⇧T</code>，左侧保留原图，右侧显示实时排版与 LaTeX 源码，核对后直接复制。</sub><br/><br/>
      <a href="docs/showcase/latex.gif"><img src="docs/showcase/latex.gif" width="100%" alt="框选 softmax 公式按 ⇧T，结果窗左侧是原图，右侧是公式预览和 LaTeX 源码"/></a>
    </td>
  </tr>
</table>

### 离线翻译与多引擎对照

<table>
  <tr>
    <td width="50%" valign="top">
      <a id="原位翻译"></a>
      <b>截图原位翻译</b><br/>
      <sub>框住外文网页按 <code>Y</code>，Apple 离线译文自动匹配原底色覆盖在原位，按住选区对比原文；按 <code>⌥Y</code> 切到<a href="docs/showcase/translate-side-by-side.gif">双栏对照</a>。</sub><br/><br/>
      <a href="docs/showcase/translate-in-place.gif"><img src="docs/showcase/translate-in-place.gif" width="100%" alt="框选英文官网 FAQ 按 Y，中文译文直接覆盖在原位且自动匹配底色"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="输入框原地翻译"></a>
      <b>输入框原地翻译并替换</b><br/>
      <sub>在 GitHub、Slack、邮件或任意输入框写完母语直接按 <code>⌥⇧X</code>，零弹窗就地翻译替换；保留 <code>⌘Z</code> 撤回原文，不污染剪贴板。</sub><br/><br/>
      <a href="docs/showcase/input-translate-replace.gif"><img src="docs/showcase/input-translate-replace.gif" width="100%" alt="在 GitHub PR 评论输入框内写完中文后按 ⌥⇧X，无需弹窗直接用 Apple 离线翻译原地替换成英文"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="划词翻译"></a>
      <b>网页划词悬浮译标</b><br/>
      <sub>在 Chrome 网页拖选句子，光标旁自动浮出译标 icon，点一下直接读 Apple 离线译文并支持 <code>⌥↩</code> 回填。<a href="#selection-button-help">没看到译标？</a></sub><br/><br/>
      <a href="docs/showcase/selection-translate-browser.webp"><img src="docs/showcase/selection-translate-browser.webp" width="100%" alt="在网页选中 The trail opens at sunrise.，点击悬浮译标，小窗显示「这条小路在日出时开放。」"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="多引擎并行翻译"></a>
      <b>多引擎并行对照与润色</b><br/>
      <sub>选中文字按 <code>⌥X</code> 或点悬浮译标，并排对比 Apple 离线（38 ms）与 DeepSeek 等模型的译文，也支持润色、纠错、解释和词典朗读。</sub><br/><br/>
      <a href="docs/showcase/stills/parallel-translate.png"><img src="docs/showcase/stills/parallel-translate.png" width="100%" alt="文本翻译小窗暗黑模式并行展示 Apple 离线翻译（38ms）与 DeepSeek（310ms），顶部提供翻译、润色、纠错、解释与回填"/></a>
    </td>
  </tr>
</table>

### 贴图、长截图、录屏与暂存架

<table>
  <tr>
    <td width="50%" valign="top">
      <a id="桌面贴图"></a>
      <b>桌面悬浮贴图（实况划词 + 原位二次修改）</b><br/>
      <sub>截完按 <code>P</code> 钉在所有窗口之上：图内直接划选复制文字，悬停外侧浮条点 <code>✎</code> 即可原位二次加框加箭头，还支持滚轮缩放、穿透与 <code>⌘</code> 拖出 PNG。</sub><br/><br/>
      <a href="docs/showcase/pin-window.gif"><img src="docs/showcase/pin-window.gif" width="100%" alt="悬浮在发布清单上的深色配置贴图：先用实况文本直接划选复制接口地址，再点顶部外侧浮条的标注按钮原位画红框和箭头完成二次修改"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="滚动长截图"></a>
      <b>双向滚动长截图</b><br/>
      <sub>按 <code>⌥F</code> 框选要滚动的区域，支持纵横双向拼接，预览实时标出当前位置。<a href="docs/showcase/outputs/trail-log.png">查看完整长图</a></sub><br/><br/>
      <a href="docs/showcase/scrolling-capture.webp"><img src="docs/showcase/scrolling-capture.webp" width="100%" alt="北岭日志滚到第 18 站，右侧同步拼接，最后展示导出的整张长图及首尾细节"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="边录边画"></a>
      <b>录屏实时标注（边录边画）</b><br/>
      <sub>MP4 走硬件 H.264，GIF 走 LZ4 磁盘暂存；录屏时可用 8 种标注工具直接画在画面上（支持常驻或 2.6 秒渐隐），录完可<a href="docs/showcase/record-and-trim.webp">裁剪首尾</a>。<a href="docs/showcase/outputs/swatch-recording.mp4?raw=true">成片 MP4</a></sub><br/><br/>
      <a href="docs/showcase/recording-ink.webp"><img src="docs/showcase/recording-ink.webp" width="100%" alt="用麦截画笔圈住靛蓝的色值，接着回放导出的视频，同一笔画保留在画面中"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="顶部暂存架"></a><a id="从菜单栏打开暂存架"></a>
      <b>顶部暂存架与拼图</b><br/>
      <sub>鼠标移到屏幕顶边呼出暂存架，按住 <code>⌘</code> 依次点选卡片排好顺序，一键送进拼图工作台。<a href="docs/showcase/outputs/coast-atlas.png">查看成品图册</a></sub><br/><br/>
      <a href="docs/showcase/top-shelf.gif"><img src="docs/showcase/top-shelf.gif" width="100%" alt="鼠标移至屏幕顶边滑出暂存架，按住 ⌘ 依次点选四张地图后点击「拼图 (4)」直接打开拼图工作台"/></a>
    </td>
  </tr>
</table>

<details>
<summary><b>展开更多操作实录（多段落原位翻译 · 截图双栏对照 · 录屏首尾裁剪 · 多图拼接工作台 · 菜单栏最近截图）</b></summary>
<br/>
<table>
  <tr>
    <td width="50%" valign="top">
      <a id="多段落原位翻译"></a>
      <b>多段落文档原位翻译</b><br/>
      <sub>框选多段英文 API 文档按 <code>Y</code>，按原排版底色就地翻译并保留框外代码，按住鼠标随时切回对比原文。</sub><br/><br/>
      <a href="docs/showcase/translate.gif"><img src="docs/showcase/translate.gif" width="100%" alt="框选 Shop API 多段落英文文档按 Y，译文自动匹配底色覆盖原位，按住鼠标对比原文"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="截图双栏翻译"></a>
      <b>截图双栏对照翻译</b><br/>
      <sub>框选后按 <code>⌥Y</code> 打开双栏窗口，左侧保留原图可划选，右侧实时核对原文与离线译文。</sub><br/><br/>
      <a href="docs/showcase/translate-side-by-side.gif"><img src="docs/showcase/translate-side-by-side.gif" width="100%" alt="双栏识字与翻译窗口左侧保留原图，右侧显示英文原文与 Apple 离线中文译文"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="录屏与裁剪"></a>
      <b>录屏与无损首尾裁剪</b><br/>
      <sub>按 <code>⌥R</code> 录下色卡切换，点剪刀拖动时间轴手柄裁剪首尾导出 MP4。<a href="docs/showcase/recording-test.zip?raw=true">离线测试页</a> · <a href="docs/showcase/outputs/swatch-recording.mp4?raw=true">成片 MP4</a></sub><br/><br/>
      <a href="docs/showcase/record-and-trim.webp"><img src="docs/showcase/record-and-trim.webp" width="100%" alt="框选测试卡，录下从苔绿到铜橙再到靛蓝的变化，随后在时间轴上裁剪首尾"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="多图拼接"></a>
      <b>多图拼接工作台</b><br/>
      <sub>横排 / 竖排 / 2–4 列网格实时切换，支持留白、渐变底色、柔影、序号角标、水印与 0.25–2× 缩放导出。<a href="docs/showcase/outputs/coast-atlas.png">查看高清成品 PNG</a></sub><br/><br/>
      <a href="docs/showcase/collage.gif"><img src="docs/showcase/collage.gif" width="100%" alt="在拼图工作台将四张沿岸地图从横排切换为 2 列网格，套用极光渐变底色、序号角标与角落水印并一键复制到剪贴板"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="从菜单栏找回最近截图"></a><a id="菜单栏入口"></a>
      <b>从菜单栏找回最近截图</b><br/>
      <sub>悬停菜单栏「最近截图」即可查看缩略图、时间与像素尺寸，单击直接复制回剪贴板。</sub><br/><br/>
      <a href="docs/showcase/menu-bar.webp"><img src="docs/showcase/menu-bar.webp" width="100%" alt="菜单中指针从「划词 / 文本翻译」移到「最近截图」，子菜单列出三张地图的缩略图、时间和尺寸"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="文档划词"></a>
      <b>文档划词小窗翻译</b><br/>
      <sub>在系统文档或编辑器里划选文字，点击光标旁小译标弹出小窗，支持词典查词、朗读与回填。</sub><br/><br/>
      <a href="docs/showcase/selection-translate.webp"><img src="docs/showcase/selection-translate.webp" width="100%" alt="在文本编辑里选中英文句子并点击悬浮译标查看译文"/></a>
    </td>
  </tr>
</table>
</details>

<details>
<summary><b>展开设置窗口预览（通用 · 快捷键 · 识字与翻译 · 模型与服务）</b></summary>
<br/>
<table>
  <tr>
    <td width="50%" valign="top">
      <a id="msnip-settings-general"></a>
      <b>通用</b> · 系统权限、外观与保存位置<br/><br/>
      <img src="docs/msnip-settings.png" width="100%" alt="明亮模式下的通用设置页，顶部显示屏幕录制与辅助功能的授权状态，下方是外观与保存位置"/>
    </td>
    <td width="50%" valign="top">
      <a id="msnip-settings-shortcuts"></a>
      <b>快捷键</b> · 全局与截图内按键、快捷键预设<br/><br/>
      <img src="docs/msnip-settings-shortcuts.png" width="100%" alt="明亮模式下的快捷键设置页，显示两组按键标签、当前预设以及按用途分组的全局快捷键"/>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="msnip-settings-ocr"></a>
      <b>识字与翻译</b> · 截图展示方式与悬浮译标<br/><br/>
      <img src="docs/msnip-settings-ocr.png" width="100%" alt="明亮模式下的识字与翻译设置页，显示原位与双栏展示方式，以及已打开的「选中文字后显示悬浮译标」"/>
    </td>
    <td width="50%" valign="top">
      <a id="msnip-settings-services"></a>
      <b>模型与服务</b> · Apple 离线翻译与语言包<br/><br/>
      <img src="docs/msnip-settings-services.png" width="100%" alt="明亮模式下的模型与服务设置页，显示当前使用的 Apple 离线翻译和中英离线模型就绪状态"/>
    </td>
  </tr>
</table>
</details>

## 安装

### Homebrew（推荐，自动识别芯片且免除首次隔离提示）

```bash
brew tap xy-tuoren/msnip https://github.com/xy-tuoren/MSnip
brew install --cask xy-tuoren/msnip/msnip
```

后续升级执行 `brew upgrade --cask msnip`（若 Homebrew 7+ 提示 untrusted tap，运行一次 `brew trust xy-tuoren/msnip`）。

### 直接下载

前往 [Releases](https://github.com/xy-tuoren/MSnip/releases/latest) 下载对应芯片压缩包（左上角苹果菜单 ›「关于本机」中写有 Apple M 为 Apple 芯片，Intel 为 Intel 芯片）：

- `MSnip-v*-macOS-arm64.zip`：Apple 芯片（M1 及以上，解压约 3 MB）
- `MSnip-v*-macOS-x86_64.zip`：Intel 芯片（解压约 4–5 MB）

解压拖入「应用程序」即可。安装包暂未经过 Apple 公证，浏览器下载后首次打开若提示「已损坏」或「无法验证开发者」，在终端执行一次 `xattr -cr /Applications/MSnip.app` 即可；后续发现新版本时，在菜单栏或设置窗左上角点击更新即可在应用内自动下载校验、覆盖并重启，无需再手动下载或再次执行命令行。

> [!IMPORTANT]
> 官方下载渠道只有 GitHub Releases 和 Homebrew。MSnip 对个人免费，如果你在别处为它付过钱，请向卖家申请退款。

**系统与权限**：支持 macOS 14 Sonoma 及以上（Apple 离线翻译需 macOS 15+）。需授予**屏幕录制**权限；**辅助功能**权限可选，用于：控件级吸附；长截图自动滚动与从框内拖动选区；优先接管冲突热键；识别编辑器内置终端；文本翻译的划词取词与译文贴回；在长截图、延时截图、录屏和暂存架打开时，前台是其他应用也能响应 `Esc` 等按键；截取展开的菜单后自动收起菜单。未授权时这些功能不可用，截图、贴图、录屏与识字照常可用。支持简体中文 / 繁體中文 / English 界面切换。

<details>
<summary><b>从源码编译（可选）</b></summary>

需要 Xcode Command Line Tools（`xcode-select --install`）：

```bash
git clone https://github.com/xy-tuoren/MSnip.git
cd MSnip
bash scripts/install.sh --rebuild
```

经常重新编译可先运行一次 `bash scripts/setup-cert.sh` 生成本机固定签名证书，后续升级无需重复授予系统权限。

</details>

## 核心功能

MSnip 常驻菜单栏、不占程序坞，零第三方依赖，待机 CPU 为 0%，会话结束立即释放全屏图像与临时缓存。

- **终端里粘贴图片路径**：复制截图后，在终端及 IDE 内置终端按 `⌘V` 自动粘贴临时 PNG 路径供 Claude Code、Codex 直接读图；在微信、Slack、浏览器与访达中按 `⌘V` 则分别粘贴图片或文件。
- **智能选区与多种截图**（`⌥A` 框选，单击定框、双击复制）：
  - **自动吸附**：精准识别程序坞、菜单栏、窗口、按钮控件与闭合卡片，过滤网页和 Electron 透明包装层；光标还在当前框里时不会跳到更大的外层框；滚轮或 `[` `]` 切换「控件 ↔ 区域 ↔ 窗口 ↔ 全屏」，按 `F` 对齐底层窗口；不需要时可在「设置 › 通用」关闭，或截图时按 `U` 临时关闭；
  - **单窗口 / 延时 / 全屏**：`⇧↩` 导出带原生透明阴影的独立窗口图；`⌥W`（1–60 秒倒计时圆环，点击立即截）方便截右键菜单与悬停态；`⌥S` 一键截取当前显示器（可设复制、保存或同时执行）；
  - **美化与导出**：右侧三个小按钮可调节圆角（`B`）、快捷水印（`J`，支持角标 / 平铺、附加日期与滚轮调大小透明度，默认关闭但记住文案并与拼图互通）和整窗对齐（`F`）；支持 PNG / JPG / HEIC / AVIF / BMP / TIFF、Retina 1× 保存与命名模板（如 `MSnip-{date}-{time}-{w}x{h}`），保存或录屏完成后右下角弹出可交互速览卡（可在设置中调整触发策略）。
- **12 种圈记标注与本机隐私打码**：
  - 矩形、椭圆、箭头、直线、画笔、荧光笔、自增序号 `①②③`、马赛克、高斯模糊、聚光灯、文字（含胶囊底色）、分段橡皮擦；支持控制柄二次编辑、`⌘C`/`⌘V`、`⌘D` 原地复制（序号自动递增）与 100 步撤销重做；
  - **一键隐私打码**：在本机识别选区内的 API Key / JWT、邮箱、手机号、18 位身份证号、IPv4 地址和银行卡号并自动遮盖，`⌘Z` 一步撤回。
- **桌面贴图、顶部暂存架与拼图工作室**：
  - **桌面贴图**（`P` / `⌥T`）：8 向等比缩放、发光边框、原图实况文本划词、`⌘ + 拖拽` 直投 `.png` 文件、`P` 鼠标穿透、多张贴图边缘磁吸对齐与原位二次标注 / 裁剪 / 旋转；
  - **顶部暂存架**（鼠标碰顶滑出 / 拖文件即弹 / `⌥Q`）：收纳最近截图、录屏、外部文件与剪贴板文本便签，支持点击复制、`⌘ + 单击` 按序多选与拖出分享；
  - **多图拼接**：横排、竖排、2–4 列网格拼接，支持画幅、间距、圆角、阴影、底色（含透明、渐变与取色）、角标、水印、导出缩放，画布内可直接二次标注。
- **滚动长截图与 GIF / MP4 录屏**：
  - **滚动长截图**（`⌥F` / 截图内按 `L`）支持上下、左右双向拼接。开始滚动前，可拖顶部标签移动选框，拖四边或四角调整大小。已授权辅助功能时，也可以直接在框内拖动。首次滚动或开启自动滚动时锁定选框。点击方向按钮切换纵横，自动滚动时手动滑动即可接管。中途完成按选框裁切，确认滚到尽头时会补入框外与正文一起滚动的连续内容。多栏窗口建议只框选滚动区，框内固定的侧栏可能重复。预览标出当前位置，`⌘Z` 可撤回上一段。快速滚动跳过一段内容时，细线会标出已核实片段之间的缺口。再次截到缺失内容后，对应的细线会自动消失。
  - **区域录屏**（`⌥R` / 截图内按 `V`）：MP4 硬件 H.264 编码（标准 / 高清 / Retina 1:1 原画，30 / 60 / 跟随屏幕刷新率），支持系统声音内录、点击波纹与快捷键角标、**8 种实时标注工具（画笔 / 荧光笔 / 箭头 / 矩形 / 椭圆 / 步骤序号 / 胶囊文字 / 聚光灯 + 2.6s 激光渐隐与撤销重做）**，录完可无损裁剪首尾（空格预览）；GIF 含三档画质并采用 LZ4 磁盘流式暂存，长录不涨内存。
- **OCR、原位翻译与 LaTeX 公式**（`⌥E` / `⌥D`）：
  - **划词与文本翻译**（默认 `⌥X`）：在支持的网页或应用里拖选文字或双击选词，点悬浮译标即可翻译（右键可关闭译标）；也可以选中文字后按 `⌥X`，没有选区时在小窗里输入；小窗支持指定或互换语种、多引擎对照、系统词典与朗读，也可用大模型润色、纠错或解释，`⌥↩` 将已完成的译文贴回原处；
  - **翻译**：段落级原位翻译（按住鼠标对照原文，`⇧↩` 复制译文文字）与双栏流式翻译；结果窗口点复制或按 `⌘↩` 后自动关闭（识字 / 翻译双栏固定时保留）；内置 Apple 离线翻译（macOS 15+），支持 OpenAI Chat / Responses、Anthropic Messages、Gemini 协议及 DeepSeek、智谱、通义、豆包、Kimi、Ollama 与自定义中转（支持主备故障切换），以及腾讯、百度、有道、DeepL；API Key 可存入系统钥匙串；拉取到的模型列表会保存，之后直接下拉选择；
  - **OCR 与扫码**：自动（默认：小块区域静默复制；大区域、长截图或识别出大量文字时打开双栏对照）、静默复制、双栏对照三种方式，截图、长截图、贴图、速览卡与暂存架的识字都按同一设置执行，按住 `⌥` 换成另一种；超长截图自动分段识别；支持 Apple 离线识别、视觉大模型、百度、腾讯、有道及自定义 HTTP 接口（兼容 Umi-OCR / PaddleOCR / RapidOCR），支持表格转 Markdown / TSV；框选命中二维码或条码时在每张码上方各自弹出小气泡（打开链接、一键复制、Wi-Fi 密码提取，支持同屏多码），贴图右键也能扫码；
  - **公式**：支持视觉大模型、SimpleTex、Mathpix 与离线基础识别（分式、上下标与希腊字母建议用前三种），离线 MathML 即时预览、联网 KaTeX 精排。
- **快捷键与冲突接管**：内置 4 套全局预设（默认左手双键 `⌥A` / `⌥S`，可选数字双键、F 键或经典三键），可在菜单栏和「设置 › 快捷键」自由录制、扫描冲突并优先接管。

## 常见问题

<details>
<summary><strong>首次打开提示「已损坏，无法打开」或「无法验证开发者」？</strong></summary>

安装包目前还没有经过 Apple 公证，macOS 会给从浏览器下载的文件加上隔离标记。在终端执行一次 `xattr -cr /Applications/MSnip.app` 就能正常打开。用 Homebrew 安装或从源码编译不会遇到这个提示。

</details>

<details>
<summary><strong>升级后需要重新授予「屏幕录制」和「辅助功能」权限吗？</strong></summary>

日常使用和重启电脑都不会丢失权限。如果你经常从源码重新编译，先运行一次 `bash scripts/setup-cert.sh` 生成本机固定证书，之后每次 `bash scripts/install.sh --rebuild` 升级都不用重新授权。

</details>

<a id="selection-button-help"></a>
<details>
<summary><strong>为什么有些网页或应用选了字，悬浮译标却没出现？</strong></summary>

1. 在 macOS「系统设置 › 隐私与安全性 › 辅助功能」中允许 MSnip，再到麦截「设置 › 识字与翻译」打开「选中文字后显示悬浮译标」。[查看设置截图](docs/msnip-settings-ocr.png)
2. 用鼠标拖选一段文字或双击一个词，松开鼠标。可以先在「文本编辑」里试一句，再用同样的手势试网页。[文本编辑实录](docs/showcase/selection-translate.webp) · [Chrome 网页实录](docs/showcase/selection-translate-browser.webp)
3. 悬浮译标通过辅助功能读取选区，不碰剪贴板。有些应用能复制文字，却没有向辅助功能提供选区。这时保留选区按 `⌥X`，麦截会按需临时复制并还原剪贴板。远程桌面和虚拟机里不会模拟按键，请先在远端复制，再粘贴到翻译小窗。密码框和密码管理器会跳过取词。图片或扫描件里的文字可用 `⌥D` 框选翻译。

</details>

<details>
<summary><strong>会联网、上传截图或收集数据吗？</strong></summary>

不会上传截图，也不收集任何数据。MSnip 没有账号、没有埋点。截图、标注、打码、Apple 离线 OCR、二维码识别、长截图、录屏和 Apple 离线翻译都在本机完成。只有三种情况会发出网络请求：

- 你在「设置 › 模型与服务」里配置或主动切换使用在线/云端翻译（含预置免 Key 的 Google 翻译）、OCR 或公式服务时，请求直接发往对应接口；
- 打开公式识别结果窗口时，会从 jsDelivr 下载固定版本、带完整性校验的 KaTeX 排版脚本，不上传任何公式内容；没有网络时自动改用离线 MathML 显示；
- 检查与安装更新：仅在打开设置窗口、点击设置窗左上角版本号，或展开菜单栏菜单且距上次检查超过 10 分钟时向 GitHub 读取最新公开版本号（复用 ETag，无更新返回 304），请求里只有 MSnip 的版本号，常驻待机时不会后台轮询联网；有新版本时设置窗左上角版本号会高亮提示，菜单顶部也会出现「更新到 …」。仅在你主动点击更新时，若缓存超过 30 秒会先核对一次最新版本，再从 GitHub Releases 下载对应架构的安装包并在本机校验 SHA-256 摘要与代码签名后替换重启（Homebrew 安装仍提示 `brew upgrade --cask msnip`）。

为了方便排查问题，MSnip 会在本机 `~/Library/Logs/MSnip` 记录运行事件和错误码（不含截图、识别或翻译内容、密钥与接口地址，总量约 1 MB 以内），只有你在「设置 › 通用」里点「复制诊断信息」时才会被复制出来。

</details>

<details>
<summary><strong>已经装了 Snipaste / PixPin 等截图工具，会冲突吗？</strong></summary>

可能会抢同一组快捷键。MSnip 的「设置 › 快捷键」可以扫描冲突，并让 MSnip 优先接管，也可以换成另一套预设或自己录制。

</details>

<details>
<summary><strong>为什么只有约 3 MB？</strong></summary>

很多截图工具会自带 Electron / Qt 运行时、浏览器内核、ONNX 或 `ffmpeg`。MSnip 只用 macOS 自带的框架（AppKit、ScreenCaptureKit、Vision、VideoToolbox、Accelerate、Translation），编译时开启 `-Osize`、LLVM Outliner 并裁掉无用符号，应用图标是程序生成的约 40 KB 调色板矢量图，英文译文表以 LZMA 压成约 39 KB，繁体中文界面在运行时由约 7 KB 的 LZMA 词组规则转换而来。打包脚本与 CI 都会校验体积上限，超标就不允许出包（详见上方「[功能与性能对比](#和常见截图工具比较)」）。

</details>

<details>
<summary><strong>为什么活动监视器里的内存比 15 MB 高？</strong></summary>

刚启动约 15 MB。每种界面第一次出现时，macOS 会建立字体、图标和色彩缓存，所以截过图后约 23 MB，用过各项功能后实测 51–62 MB。这些缓存只在第一次时建立，之后反复使用不会再涨，放着不用时系统还会回收一部分（实测空闲 10 分钟从 62 MB 降到 57 MB）。如果同一个功能反复使用后内存一直上涨，那才不正常，欢迎[提 Issue](https://github.com/xy-tuoren/MSnip/issues)。完整数据见 [内存实测](docs/MEMORY_ZH.md)。

</details>

<details>
<summary><strong>可以商用吗？为什么不是 MIT？</strong></summary>

MSnip 采用 PolyForm Noncommercial 1.0.0 协议：源码公开，个人学习、研究和非商业使用免费，但不允许直接售卖、换皮分发或集成到付费产品里。需要商业授权请[提 Issue](https://github.com/xy-tuoren/MSnip/issues) 联系作者。

</details>

<details>
<summary><strong>自动化调用、架构与性能指标（Raycast / URL Scheme / 源码开发）</strong></summary>

#### URL Scheme 与命令行唤起

支持 Raycast、Alfred、快捷指令与脚本调用（外部触发全屏截图会先打开确认界面，防止第三方程序借用屏幕录制权限静默抓屏）：

```bash
open "msnip://capture"     # 也支持 translate、ocr、silent-ocr、shelf、long、record、pin、settings
# 已运行实例也可通过命令行参数唤起：MSnip --enter=ocr|shelf|long|video|pin
```

#### 构建与目录结构

零第三方依赖：核心算法与数据模型位于 `MSnipCore`（独立可测），AppKit 接入层位于 `MSnip`；CI 守门单文件 `≤ 800` 行并运行 1,350+ 项单测断言。

```bash
swift build                          # 编译检查
swift run MSnipTests                 # 运行全部单元测试
bash scripts/bundle.sh               # 打包本机架构版本（arm64 解压约 3 MB）
bash scripts/bundle.sh --arch x86_64 # 交叉编译 Intel 版本（解压约 4–5 MB）
```

```text
Sources/
├── MSnipCore/      # 几何与吸附探测、标注模型、图像渲染、长图拼接、GIF / MP4 编码、OCR 与翻译配置
├── MSnip/          # 菜单栏、截图界面、贴图、暂存架、拼图、录屏、OCR / 翻译窗口与设置
└── MSnipTests/     # 不依赖外部框架的单元测试
scripts/            # bundle.sh / generate-icon.swift / install.sh / notarize.sh / setup-cert.sh / update-cask.sh
```

#### 体积与性能实测

| 项目 | 数值 | 说明 |
| :--- | :--- | :--- |
| Apple 芯片版（arm64） | 约 3 MB（Zip 约 2 MB） | 绝大部分为裁剪后的 Mach-O（约 97%）；打包与 CI 校验体积上限 |
| Intel 版（x86_64） | 约 4–5 MB（Zip 约 2–3 MB） | 打包与 CI 校验体积上限 |
| 资源文件 | 图标约 40 KB · LZMA 译文约 45 KB | 纯代码生成的调色板矢量图标集 + LZMA 压缩的英文译文表与繁体中文转换规则 |
| 启动内存 / CPU / 依赖 | 15 MB / 0.0% / 0 外部依赖 | 纯事件驱动零轮询 |
| 日常截图后内存 | 约 23 MB | 连续截图不再增长 |
| 用过各项功能后 | 51–62 MB | 两组实测；每项功能只在第一次使用时增长（系统缓存），重复使用不再增长；`leaks` 0 泄漏；关窗即释控制器；`--vision-worker` 识字时占 50–140 MB，闲置 25s 退出全部归还。[实测数据](docs/MEMORY_ZH.md) |
| 覆盖层交互刷新率 | 跟随显示器 | ProMotion 屏幕最高 120Hz |

</details>

## 反馈、鸣谢与许可协议

- 遇到问题或有建议欢迎[提 Issue](https://github.com/xy-tuoren/MSnip/issues)（附上「设置 › 通用 › 复制诊断信息」能更快定位）；如果 MSnip 帮到了你，欢迎点个 ⭐ Star。
- 感谢 [LINUX DO](https://linux.do/) 社区各位佬友的反馈、建议与支持，也感谢 macOS 效率工具生态里众多优秀作品带来的启发。
- **许可协议**：采用 [PolyForm Noncommercial License 1.0.0](LICENSE)（SPDX：`PolyForm-Noncommercial-1.0.0`，源码公开，非 OSI 开源协议）——**允许**个人学习、研究与非商业免费使用、编译及保留声明的非商业分享；**禁止**未经作者书面授权的任何商业售卖、换皮分发或集成至付费产品/服务；**商业授权**请通过 [GitHub Issues](https://github.com/xy-tuoren/MSnip/issues) 联系。

## Star History

<a href="https://www.star-history.com/#xy-tuoren/MSnip&Date">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=xy-tuoren/MSnip&type=Date&theme=dark" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=xy-tuoren/MSnip&type=Date" />
   <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=xy-tuoren/MSnip&type=Date" />
 </picture>
</a>

<div align="center">

<img src="docs/msnip-icon.png" width="96" alt="MSnip 图标">

# MSnip（麦截）

**约 3 MB 的原生 Mac 截图工具，个人免费**

支持滚动长截图、桌面贴图、录屏和离线 OCR，也能直接在原图上看译文。

<p>
  <a href="https://github.com/xy-tuoren/MSnip/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/xy-tuoren/MSnip?style=flat-square&label=release&color=0C6EF3"></a>
  <a href="https://github.com/xy-tuoren/MSnip/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/xy-tuoren/MSnip/ci.yml?style=flat-square&label=CI"></a>
  <a href="#和常见截图工具比较"><img alt="Swift 0 Deps" src="https://img.shields.io/badge/Swift-0_Deps-F05138?style=flat-square&logo=swift&logoColor=white"></a>
  <a href="#和常见截图工具比较"><img alt="体积约 3 MB" src="https://img.shields.io/badge/size-~3_MB-16A34A?style=flat-square"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111827?style=flat-square&logo=apple&logoColor=white">
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-PolyForm_Noncommercial-D97706?style=flat-square"></a>
  <a href="https://linux.do/"><img alt="LINUX DO" src="https://img.shields.io/badge/LINUX_DO-Community-1677FF?style=flat-square"></a>
</p>

[**官网**](https://msnip.online/) · [**快速安装**](#快速安装) · [功能对比](#和常见截图工具比较) · [产品全览](#操作实录) · [核心功能](#核心功能) · [常见问题](#常见问题) · [English](README.md)

</div>

[![麦截框选报错，遮住 API Key 和邮箱，原位翻译报错信息，再将 PNG 路径粘贴到终端](docs/showcase/hero.gif)](https://msnip.online/)

<p align="center"><sub>按 <code>⌥A</code> 框选报错，打码、翻译后复制。按 <code>⌘V</code>，在终端贴出 PNG 路径，在聊天窗口贴出图片。</sub></p>

<a id="快速安装"></a>
## 快速安装

```bash
brew tap xy-tuoren/msnip https://github.com/xy-tuoren/MSnip
brew install --cask xy-tuoren/msnip/msnip
```

<sub>Homebrew 会自动匹配芯片。可在应用内更新，或运行 <code>brew upgrade --cask msnip</code>。<a href="https://github.com/xy-tuoren/MSnip/releases/latest">下载 ZIP</a> · <a href="#安装">安装与权限</a></sub>

<details>
<summary>Homebrew 7.0.0 或 7.0.1 提示 <code>untrusted tap</code>？</summary>

[Homebrew 7.0.2](https://github.com/Homebrew/brew/releases/tag/7.0.2) 已修复此问题。运行 `brew update` 后，重新执行上方两条安装命令。

如果暂时无法更新，可先运行 `brew trust --cask xy-tuoren/msnip/msnip` 单独信任 MSnip，再从 `brew tap` 开始重试。

</details>

<a id="和常见截图工具比较"></a>
## 功能与性能对比

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/showcase/footprint-zh-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/showcase/footprint-zh-light.svg" />
  <img src="docs/showcase/footprint-zh-light.svg" width="100%" alt="MSnip 约 3 MB 体积对比、内部文件占比与常驻性能实测" />
</picture>

麦截用 Swift 和 macOS 原生框架开发，零第三方依赖。[内存实测](docs/MEMORY_ZH.md)显示，刚启动时占用约 15 MB，日常截图后约 23 MB。离线识字进程闲置 25 秒后自动退出。

| | [macOS 自带](https://msnip.online/guides/free-mac-screenshot-tools/) | [Shottr](https://msnip.online/vs/shottr/) | [Snipaste](https://msnip.online/vs/snipaste-mac/) | [CleanShot X](https://msnip.online/vs/cleanshot-x/) | [PixPin](https://msnip.online/vs/pixpin/) | **MSnip** |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **价格** | 免费 | 免费 / $12 | 免费 / Pro $8.99 起 | $35（含 1 年更新） | 免费 / 会员 ¥80/年 | **个人免费** |
| **体积与技术栈** | 系统内置 | ~2–3 MB · Swift | ~37 MB · Qt | ~70 MB · Swift | ~280 MB · Qt / ONNX | **约 3 MB · 原生 Swift（0 依赖）** |
| **待机与识字内存** | 系统托管 | 系统 Vision | 内置模型 | 含云服务 · Vision | 内置 ONNX | **启动 15 MB · 截图后 23 MB · 0% CPU · 识字 25s 释放** |
| **滚动长截图** | — | ✓ | — | ✓ 纵 + 横 | ✓ | **✓ 纵 + 横（双向拼接）** |
| **录屏** | ✓ 视频 | — | — | ✓ 视频 + GIF | ✓ 视频 + GIF | **✓ H.264 MP4 + LZ4 GIF，边录边画与裁剪** |
| **文字识别（OCR）** | 用「预览」打开后可用 | ✓ | ✓ Pro | ✓ | ✓ | **✓ 离线，支持表格转 Markdown / 云与视觉模型** |
| **二维码 / 条码** | — | ✓ | — | — | ✓ | **✓ 同屏多码气泡 + Wi-Fi 密码提取** |
| **截图与划词翻译** | 用「预览」打开后可用 | — | — | — | ✓ 会员（截图） | **✓ 离线原位 / 双栏 / 划词 / 多引擎并行 / 回填** |
| **公式转 LaTeX** | — | — | — | — | ✓ 会员 | **✓ 离线基础 + 云与视觉模型** |
| **自动识别并打码** | — | — | — | — | ✓ | **✓ 本机离线一键打码** |
| **终端粘贴图片路径** | — | — | — | — | — | **✓** |

<sub>整理自 2026 年 12 月各官网与公开安装包（按原价），「—」表示未提及或不支持。</sub>

<a id="操作实录"></a>
## 产品全览

<a href="https://msnip.online/"><img src="docs/showcase/bento-zh.png" width="100%" alt="MSnip 产品全览：截图原位覆盖翻译、划词与多引擎并行对照、双向滚动长截图、同屏多二维码与快捷水印" /></a>

<p align="center"><sub><a href="https://msnip.online/">互动演示</a> · <a href="docs/showcase/README.md">完整图库</a> · <a href="https://msnip.online/guides/mac-scrolling-screenshot/">滚动长截图</a> · <a href="https://msnip.online/guides/mac-screenshot-translate/">截图翻译</a> · <a href="https://msnip.online/guides/">全部教程</a></sub></p>

<details>
<summary><b>查看全部 14 组演示</b></summary>
<br/>
<table>
  <tr>
    <td width="50%" valign="top">
      <a id="原位翻译"></a>
      <b>截图原位翻译</b><br/>
      <sub>框住外文按 <code>Y</code>，Apple 离线译文自动匹配原底色覆盖在原位，按住对比原文；按 <code>⌥Y</code> 切到<a href="docs/showcase/translate-side-by-side.gif">双栏对照</a>。</sub><br/><br/>
      <a href="docs/showcase/translate-in-place.gif"><img src="docs/showcase/translate-in-place.gif" width="100%" alt="截图原位覆盖翻译"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="输入框原地翻译"></a>
      <b>输入框原地翻译并替换</b><br/>
      <sub>在 GitHub、Slack 或邮件输入框写完中文按 <code>⌥⇧X</code>，零弹窗原地替换成英文，保留 <code>⌘Z</code> 撤回。</sub><br/><br/>
      <a href="docs/showcase/input-translate-replace.gif"><img src="docs/showcase/input-translate-replace.gif" width="100%" alt="输入框原地翻译替换"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="划词翻译"></a><a id="文档划词"></a>
      <b>划词工具条</b><br/>
      <sub>选中文字弹出类 PopClip 动作条，可排序定制翻译、搜索、开链接/路径、贴便签色卡、暂存与追加复制。<a href="#selection-button-help">没看到工具条？</a></sub><br/><br/>
      <a href="docs/showcase/selection-translate-browser.gif"><img src="docs/showcase/selection-translate-browser.gif" width="100%" alt="划词工具条"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="多引擎并行翻译"></a>
      <b>多引擎并行对照与润色</b><br/>
      <sub>并排对比 Apple 离线（38 ms）与大模型译文，支持固定窗位、拖拽排序、会话缓存与润色/纠错/解释。</sub><br/><br/>
      <a href="docs/showcase/stills/parallel-translate.png"><img src="docs/showcase/stills/parallel-translate.png" width="100%" alt="多引擎并行对照翻译"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="桌面贴图"></a>
      <b>桌面悬浮贴图（实况划词 + 二次修改）</b><br/>
      <sub>按 <code>P</code> 置顶贴图：直接划选复制图内文字、点 <code>✎</code> 原位二次标注、滚轮缩放、穿透与 <code>⌘</code> 拖出 PNG。</sub><br/><br/>
      <a href="docs/showcase/pin-window.gif"><img src="docs/showcase/pin-window.gif" width="100%" alt="桌面悬浮贴图"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="滚动长截图"></a>
      <b>双向滚动长截图</b><br/>
      <sub>按 <code>⌥F</code> 框选，支持纵横双向拼接与自动滚动随时手动接管。<a href="docs/showcase/outputs/trail-log.png">查看完整长图</a></sub><br/><br/>
      <a href="docs/showcase/scrolling-capture.gif"><img src="docs/showcase/scrolling-capture.gif" width="100%" alt="双向滚动长截图"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="边录边画"></a><a id="录屏与裁剪"></a>
      <b>录屏实时标注与无损裁剪</b><br/>
      <sub>硬件 H.264 MP4 与 LZ4 GIF，支持 8 种边录边画工具（常驻或 2.6s 渐隐）与首尾裁剪。<a href="docs/showcase/record-and-trim.gif">裁剪演示</a></sub><br/><br/>
      <a href="docs/showcase/recording-ink.gif"><img src="docs/showcase/recording-ink.gif" width="100%" alt="录屏边录边画"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="顶部暂存架"></a><a id="从菜单栏打开暂存架"></a><a id="多图拼接"></a>
      <b>顶部暂存架与多图拼图</b><br/>
      <sub>碰顶边滑出暂存架（自动避让刘海/灵动岛），<code>⌘</code> 多选一键进拼图工作台。<a href="docs/showcase/collage.gif">拼图演示</a></sub><br/><br/>
      <a href="docs/showcase/top-shelf.gif"><img src="docs/showcase/top-shelf.gif" width="100%" alt="顶部暂存架与拼图"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="一键打码"></a>
      <b>本机一键隐私打码</b><br/>
      <sub>本机自动识别并遮住 API Key、邮箱、手机号与卡号，保留变量名清晰可读（<code>⌘Z</code> 撤回）。</sub><br/><br/>
      <a href="docs/showcase/stills/redaction.png"><img src="docs/showcase/stills/redaction.png" width="100%" alt="一键隐私打码"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="多码识别与水印"></a>
      <b>多码识别与快捷水印</b><br/>
      <sub>同屏识别多张二维码各自浮出气泡，支持提取 Wi-Fi 密码、调圆角与平铺/角标水印。</sub><br/><br/>
      <a href="docs/showcase/stills/multi-qr-watermark.png"><img src="docs/showcase/stills/multi-qr-watermark.png" width="100%" alt="多码识别与水印"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="表格识字"></a>
      <b>表格识字转 Markdown</b><br/>
      <sub>框住表格按 <code>T</code> 离线识别，一键复制为保留行列结构的 Markdown 或 TSV。</sub><br/><br/>
      <a href="docs/showcase/table-ocr.gif"><img src="docs/showcase/table-ocr.gif" width="100%" alt="表格识字转 Markdown"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="公式识别"></a>
      <b>公式识别转 LaTeX</b><br/>
      <sub>框选公式按 <code>⇧T</code>，左原图、右实时渲染预览与 LaTeX 源码。</sub><br/><br/>
      <a href="docs/showcase/latex.gif"><img src="docs/showcase/latex.gif" width="100%" alt="公式转 LaTeX"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="多段落原位翻译"></a><a id="截图双栏翻译"></a>
      <b>多段落原位与双栏对照</b><br/>
      <sub>多段文档原位翻译并保留代码块不误译，或按 <code>⌥Y</code> 打开<a href="docs/showcase/translate-side-by-side.gif">双栏对照窗口</a>。</sub><br/><br/>
      <a href="docs/showcase/translate.gif"><img src="docs/showcase/translate.gif" width="100%" alt="多段落原位翻译"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="从菜单栏找回最近截图"></a><a id="菜单栏入口"></a>
      <b>菜单栏最近截图历史</b><br/>
      <sub>悬停菜单栏「最近截图」预览缩略图、时间与尺寸，单击直接复制回剪贴板。</sub><br/><br/>
      <a href="docs/showcase/menu-bar.gif"><img src="docs/showcase/menu-bar.gif" width="100%" alt="菜单栏最近截图"/></a>
    </td>
  </tr>
</table>
</details>

<details>
<summary><b>预览设置窗口</b></summary>
<br/>
<table>
  <tr>
    <td width="50%" valign="top">
      <a id="msnip-settings-general"></a>
      <b>通用</b> · 经典、磨砂与液态玻璃外观<br/><br/>
      <img src="docs/msnip-settings.png" width="100%" alt="通用设置"/>
    </td>
    <td width="50%" valign="top">
      <a id="msnip-settings-shortcuts"></a>
      <b>快捷键</b> · 预设、录键与冲突体检<br/><br/>
      <img src="docs/msnip-settings-shortcuts.png" width="100%" alt="快捷键设置"/>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="msnip-settings-ocr"></a>
      <b>识字与翻译</b> · 展示方式与窗口位置<br/><br/>
      <img src="docs/msnip-settings-ocr.png" width="100%" alt="识字与翻译设置"/>
    </td>
    <td width="50%" valign="top">
      <a id="msnip-settings-services"></a>
      <b>模型与服务</b> · Apple、百度、DeepL、OpenAI、Ollama 等<br/><br/>
      <img src="docs/msnip-settings-services.png" width="100%" alt="模型与服务设置"/>
    </td>
  </tr>
</table>
</details>

<a id="核心功能"></a>
## 核心功能

| 功能 | 默认快捷键 |
| --- | --- |
| [截图与标注](https://msnip.online/guides/mac-screenshot-shortcuts/) | `⌥A` 框选区域、窗口或控件，可用 12 种工具标注，也能在本机一键打码。`⌥W` 延时截图。 |
| [滚动长截图](https://msnip.online/guides/mac-scrolling-screenshot/) | `⌥F` 框选后，上下或左右滚动即可拼接。自动滚动时可随时手动接管。 |
| [贴图与拼图](https://msnip.online/guides/mac-pin-screenshot/) | 框选后按 `P` 将截图置顶。按 `⌥Q` 打开暂存架，可将多张图拼成一张。 |
| [识字与公式](https://msnip.online/guides/mac-ocr-latex-table/) | `⌥E` 离线识字，支持表格转 Markdown。用 `⌥A` 框选公式后按 `⇧T` 转成 LaTeX。 |
| [划词与翻译](https://msnip.online/guides/mac-selection-translate/) | `⌥D` 截图翻译，`⌥X` 划词翻译，`⌥⇧X` 原地替换输入。拖选文字会弹出类 PopClip 的可定制动作条，支持搜索、开链接与本地路径、贴便签/色卡、暂存及追加/单行复制。 |
| [录屏](https://msnip.online/guides/mac-gif-screen-recorder/) | `⌥R` 录制 GIF 或 MP4，可边录边画，录完再裁剪。MP4 可同时录制系统声音和麦克风。 |
| [粘贴](https://msnip.online/guides/claude-code-paste-image/) | `⌘V` 在聊天窗口贴图片，在访达贴文件。在终端使用 Claude Code 或 Codex 时，贴出的是 PNG 路径。 |

<a id="安装"></a>
## 直接下载与系统权限

前往 [GitHub Releases](https://github.com/xy-tuoren/MSnip/releases/latest) 下载对应芯片压缩包（左上角苹果菜单 ›「关于本机」）：

- `MSnip-v*-macOS-arm64.zip`：Apple 芯片（M1 及以上，解压约 3 MB）
- `MSnip-v*-macOS-x86_64.zip`：Intel 芯片（解压约 4–5 MB）

解压拖入「应用程序」即可。浏览器直下包暂未经过 Apple 公证，首次打开若提示「已损坏」或「无法验证开发者」，在终端执行一次 `xattr -cr /Applications/MSnip.app` 即可；后续可在应用内一键下载、校验签名并自动重启升级。

> [!IMPORTANT]
> 官方下载渠道只有 GitHub Releases 和 Homebrew。MSnip 对个人免费，如在别处付费购买请申请退款。

**系统与权限**：支持 macOS 14 Sonoma 及以上（Apple 离线翻译需 macOS 15+）。仅**屏幕录制**为必需权限；**辅助功能**为可选（开启后支持控件级吸附、长截图自动滚动、划词工具条、译文原地回填、终端识别与冲突热键接管）。

<details>
<summary><b>从源码编译（可选）</b></summary>

需要 Xcode Command Line Tools（`xcode-select --install`）：

```bash
git clone https://github.com/xy-tuoren/MSnip.git
cd MSnip
bash scripts/install.sh --rebuild
```

经常重编可先运行一次 `bash scripts/setup-cert.sh` 生成本机固定签名证书，后续升级免重授权限。

</details>

<a id="常见问题"></a>
## 常见问题

<details>
<summary><strong>首次打开提示「已损坏，无法打开」或「无法验证开发者」？</strong></summary>

浏览器下载的包暂未经过 Apple 公证，macOS 会附加隔离标记。在终端运行一次 `xattr -cr /Applications/MSnip.app` 即可正常打开；用 Homebrew 安装或从源码编译不会遇到该提示。

</details>

<details>
<summary><strong>升级后需要重新授予权限吗？</strong></summary>

日常使用和重启电脑不会掉权限。若经常从源码重编，先运行一次 `bash scripts/setup-cert.sh` 生成本机固定证书，之后 `bash scripts/install.sh --rebuild` 升级均无需重新授权。

</details>

<details>
<summary><strong>怎样只把选中的截图放到暂存架？</strong></summary>

在「设置 › 通用」关闭「截图自动加入暂存架」。框选后点贴图与保存之间的书签图标。暂存成功后会退出截图，不会把图片复制到剪贴板。也可以打开「最近截图」的大图预览，选择「更多 › 加入暂存架」。

「最近截图」默认保留 15 张，超出后移除最早的截图。手动暂存最多可保留 24 张图片，清空或关闭历史也能在架上找到它们。从暂存架移除图片不会删除最近截图。两处共用本机缓存，需要长期保留的图片请另存为文件。

</details>

<details>
<summary><strong>复制的录屏和截图会一直保留吗？</strong></summary>

录屏点「复制」后，剪贴板和暂存架引用同一份临时 GIF 或 MP4。MSnip 启动或开始录屏时，会清理超过 24 小时的临时录屏，跳过剪贴板仍在使用的文件和自动保存失败的原片。需要长期保留的录屏请点「保存」或「另存为」。

截图按「最近截图」的张数保留。终端粘贴路径或拖放时按需生成的临时 PNG，超过 2 小时后会在启动或下次生成同类文件时清理。

</details>

<a id="selection-button-help"></a>
<details>
<summary><strong>为什么有些网页或应用选了字，划词工具条却没出现？</strong></summary>

1. 在系统「隐私与安全性 › 辅助功能」中允许 MSnip，并在「设置 › 识字与翻译」开启「选中文字后显示划词工具条」。
2. 拖选文字或双击选词后松开。仅勾选了「打开链接」或「打开路径」时，选中对应内容才会显示工具条。
3. MSnip 优先通过辅助功能读取选区，也能读取终端自动复制的文字。在部分应用中，取不到选区时会尝试临时复制，再还原剪贴板。密码框会跳过。仍无法取词时，可按 `⌥X` 打开翻译小窗并手动粘贴。图片或扫描件请用 `⌥D` 框选翻译。

工具条显示时，连按两次 Control 进入键盘操作。用方向键、Tab 或 Shift + Tab 选择动作，回车或空格执行，Esc 关闭。

</details>

<details>
<summary><strong>怎样暂存选中文字、连续复制多段，或去掉 PDF 的断行？</strong></summary>

在「设置 › 识字与翻译 › 划词 › 划词工具条动作」勾选「加入暂存架」和「复制」。

- 点书签把选中文字放到顶部暂存架，保留剪贴板内容。再次暂存同一段文字会将它移到最前面。
- 第一段点「复制」，后续每段按住 `⌥` 点「复制」，或点旁边的小箭头选「追加复制」。各段以换行分隔，最后按一次 `⌘V` 即可粘贴。剪贴板中有图片或文件时无法追加。
- 选中多行文字后，按住 `⇧` 点「复制」，或点小箭头选「复制为一行」。换行和空行都会合并，普通点按仍保留原文。
- 悬停在「复制」上或点旁边的小箭头可以查看快捷操作。用键盘聚焦「复制」后，`⌥↩` 追加，`⇧↩` 复制为一行。

</details>

<details>
<summary><strong>如何打开相对路径？</strong></summary>

选中 `Sources/MSnip/main.swift:183`、`./scripts/bundle.sh` 或 `README.md`，点击划词工具条上带放大镜的文件夹图标「查找本机路径」。按住 ⌥ 点击可在访达中定位文件。脚本、可执行文件和应用包只在访达中显示。

如果文件默认用 Cursor、VS Code 或支持跳行的 JetBrains 编辑器打开，绝对路径和相对路径都能定位到代码行。`:4:35` 跳到第 4 行第 35 列，`:4-35` 和 `#L4-L35` 跳到第 4 行。其他应用照常打开文件。

点击后，MSnip 优先使用来源窗口提供的文档目录或工作目录，并按需核对项目根目录。找不到起点或普通路径未命中时，会按文件名查询个人目录的本机 Spotlight 索引，再核对选中的各级目录。只有一个匹配目录时直接在访达打开。多个结果会列出所在目录，可用方向键和回车选择，按 Esc 取消，截图快捷键仍可用。仅凭文件名匹配，或当前目录未命中而从其他位置找到单个文件时，先在提示里确认位置。`../` 必须有可靠起点，且不能越出项目。

无需添加搜索目录。MSnip 不扫描磁盘、不上传路径，最近一次选择只保存在内存中，用于将同一窗口的候选目录排在前面。可在「设置 › 识字与翻译 › 划词 › 划词工具条动作」取消勾选「打开路径」。

</details>

<details>
<summary><strong>会联网、上传截图或收集数据吗？</strong></summary>

MSnip 无需账号，不收集使用统计。截图默认保存在本机。以下操作会使用网络。

- 使用在线翻译（含内置免 Key Google 翻译）、AI 润色或解释、云端 OCR 或公式识别时，所选服务会收到处理任务所需的文字或图片。
- 点击划词工具条的「搜索」时，MSnip 将选中文字合并成一行，取前 300 个字符，通过默认浏览器发送给 Bing（默认）、Google 或百度。单纯划词不会发起搜索。在「设置 › 识字与翻译 › 划词 › 划词工具条动作」取消勾选「搜索」即可关闭。点击「打开链接」会在默认浏览器中访问所选网址。
- 打开公式窗口时，MSnip 会从 jsDelivr 加载固定版本、带完整性校验的 KaTeX 脚本。加载脚本不上传公式，离线时使用 MathML。
- 打开设置或展开菜单栏时，若距上次检查已超过 10 分钟，MSnip 会向 GitHub 查询最新版本。检查会复用 ETag，空闲时不轮询。

本地日志位于 `~/Library/Logs/MSnip`，约 1 MB 以内，不含截图、选中文字或密钥。点击「复制诊断信息」才会导出。

</details>

<details>
<summary><strong>已经装了 Snipaste / PixPin 等截图工具，会冲突吗？</strong></summary>

在「设置 › 快捷键」里点冲突体检即可查看占用并让 MSnip 优先接管，也可切换 4 套内置预设或自定义录键。

</details>

<details>
<summary><strong>为什么只有约 3 MB？为什么活动监视器里内存比 15 MB 高？</strong></summary>

MSnip 只调用 macOS 自带框架，编译启用 `-Osize`、LLVM Outliner 与符号裁剪，图标约 40 KB，多语 LZMA 词表共约 45 KB（CI 强制校验体积红线）。刚启动约 15 MB，首次打开各类界面时系统会建立字体、图标和色彩缓存（日常截图后约 23 MB，用过全部功能后实测 51–62 MB，重复使用不涨，0 泄漏）。详见 [内存实测](docs/MEMORY_ZH.md)。

</details>

<details>
<summary><strong>可以商用吗？为什么不是 MIT？</strong></summary>

采用 [PolyForm Noncommercial 1.0.0](LICENSE) 协议：源码公开，个人学习、研究和非商业使用免费；不允许未经授权的商业售卖、换皮分发或集成到付费产品。需要商业授权请通过 [GitHub Issues](https://github.com/xy-tuoren/MSnip/issues) 联系。

</details>

<details>
<summary><strong>自动化调用、架构与性能指标（Raycast / URL Scheme / 源码开发）</strong></summary>

#### URL Scheme 与命令行唤起

支持 Raycast、Alfred、快捷指令与脚本调用（外部触发截图始终弹出交互确认界面）：

```bash
open "msnip://capture"     # 也支持 translate、ocr、silent-ocr、shelf、long、record、pin、settings
# 唤起运行中实例：MSnip --enter=ocr|shelf|long|video|pin
```

#### 构建与架构

零第三方依赖：核心算法位于 `MSnipCore`（独立可测），AppKit 接入层位于 `MSnip`；CI 守门单文件 `≤ 800` 行并运行 **3,580+ 项单测断言**。

```bash
swift build                          # 编译检查
swift run MSnipTests                 # 运行全部单元测试
bash scripts/bundle.sh               # 打包本机架构（arm64 解压约 3 MB）
bash scripts/bundle.sh --arch x86_64 # 交叉编译 Intel 版（解压约 4–5 MB）
```

| 项目 | 数值 | 说明 |
| :--- | :--- | :--- |
| Apple 芯片版（`arm64`） | 约 3 MB（Zip 约 1.9 MB） | 约 96% 为裁剪后 Mach-O；CI 校验体积红线 |
| Intel 版（`x86_64`） | 约 4–5 MB（Zip 约 2.4 MB） | CI 校验体积红线 |
| 资源文件 | 图标约 40 KB · LZMA 译文约 45 KB | 程序生成矢量图标 + 索引压缩多语词表 |
| 启动 / 日常内存与 CPU | 15 MB / 约 23 MB / 0.0% 待机 CPU | 全功能后 51–62 MB，`leaks` 0 泄漏，识字子进程 25s 退出释放 |
| 覆盖层刷新率 | 跟随显示器 | ProMotion 最高 120Hz |

</details>

## 反馈、鸣谢与许可协议

- 遇到问题或有建议欢迎 [提 Issue](https://github.com/xy-tuoren/MSnip/issues)（附上「设置 › 通用 › 复制诊断信息」便于定位）。
- 感谢 [LINUX DO](https://linux.do/) 社区各位佬友的反馈与建议，也感谢 macOS 效率工具生态中众多优秀作品的启发。
- **许可协议**：采用 [PolyForm Noncommercial License 1.0.0](LICENSE)（SPDX：`PolyForm-Noncommercial-1.0.0`，源码公开）——允许个人、研究与非商业免费使用与保留声明的非商业分享；未经书面授权禁止商用、售卖、换皮分发或集成到付费产品。

## 支持 MSnip

如果 MSnip 帮到了你，欢迎通过微信、支付宝，或海外渠道 [Ko-fi](https://ko-fi.com/xyworks)（支持银行卡与 PayPal）/ [PayPal.Me](https://paypal.me/xyworks) 赞助任意金额。感谢你的支持！

赞助将用于支付 Apple 开发者年费（99 美元/年），以便为 MSnip 提供 Developer ID 签名和 Apple 公证，让安装和更新更方便。

赞助完全自愿，不影响任何功能的使用。

<p align="center">
  <a href="https://ko-fi.com/xyworks"><img src="https://img.shields.io/badge/Ko--fi-海外银行卡_/_PayPal-FF5E5B?style=for-the-badge&logo=ko-fi&logoColor=white" alt="通过 Ko-fi 支持 MSnip"></a>
  <a href="https://paypal.me/xyworks"><img src="https://img.shields.io/badge/PayPal.Me-xyworks-00457C?style=for-the-badge&logo=paypal&logoColor=white" alt="通过 PayPal.Me 支持 MSnip"></a>
</p>

<p align="center">
  <img src="docs/wechat-pay.jpg" width="280" alt="通过微信支付赞助 MSnip 的收款码">
  <img src="docs/alipay.jpg" width="254" alt="通过支付宝赞助 MSnip 的收款码">
</p>

## Star 增长曲线

<a href="https://www.star-history.com/#xy-tuoren/MSnip&amp;Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=xy-tuoren/MSnip&amp;type=Date&amp;theme=dark">
    <img src="https://api.star-history.com/svg?repos=xy-tuoren/MSnip&amp;type=Date" alt="MSnip 在 GitHub 上的 Star 数量随时间的变化">
  </picture>
</a>

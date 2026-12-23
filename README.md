<div align="center">

<img src="docs/msnip-icon.png" width="96" alt="MSnip icon">

# MSnip

**A native Mac screenshot tool and screen recorder, free for personal use**

Capture scrolling pages, pin screenshots, extract text offline, or translate it in place.

<p>
  <a href="https://github.com/xy-tuoren/MSnip/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/xy-tuoren/MSnip?style=flat-square&label=release&color=0C6EF3"></a>
  <a href="https://github.com/xy-tuoren/MSnip/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/xy-tuoren/MSnip/ci.yml?style=flat-square&label=CI"></a>
  <a href="#how-it-compares"><img alt="Swift 0 Deps" src="https://img.shields.io/badge/Swift-0_Deps-F05138?style=flat-square&logo=swift&logoColor=white"></a>
  <a href="#how-it-compares"><img alt="App Size ~3 MB" src="https://img.shields.io/badge/size-~3_MB-16A34A?style=flat-square"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111827?style=flat-square&logo=apple&logoColor=white">
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-PolyForm_Noncommercial-D97706?style=flat-square"></a>
  <a href="https://ko-fi.com/xyworks"><img alt="Support on Ko-fi" src="https://img.shields.io/badge/Ko--fi-Support-FF5E5B?style=flat-square&logo=ko-fi&logoColor=white"></a>
</p>

[**Website**](https://msnip.online/en/) · [**Install**](#quick-install) · [Compare](#how-it-compares) · [Overview](#see-it-in-action) · [Features](#features) · [FAQ](#faq) · [简体中文](README_ZH.md)

</div>

[![MSnip captures an error, masks an API key and email address, translates the message, and pastes the PNG path into Terminal](docs/showcase/hero-en.gif)](https://msnip.online/en/)

<p align="center"><sub>Capture an error with <code>⌥A</code>, redact secrets, and translate it. Copy once, then use <code>⌘V</code> to paste the PNG path in Terminal or the image in chat.</sub></p>

<a id="quick-install"></a>
## Quick Install

```bash
brew tap xy-tuoren/msnip https://github.com/xy-tuoren/MSnip
brew install --cask xy-tuoren/msnip/msnip
```

<sub>Homebrew picks the right build for your Mac. Update in the app or run <code>brew upgrade --cask msnip</code>. <a href="https://github.com/xy-tuoren/MSnip/releases/latest">Download ZIP</a> · <a href="#install">Setup &amp; permissions</a></sub>

<details>
<summary>Seeing <code>untrusted tap</code> on Homebrew 7.0.0 or 7.0.1?</summary>

[Homebrew 7.0.2](https://github.com/Homebrew/brew/releases/tag/7.0.2) fixed this issue. Run `brew update`, then retry both commands above.

If you can’t update, run `brew trust --cask xy-tuoren/msnip/msnip` to trust only MSnip, then retry starting with `brew tap`.

</details>

<a id="how-it-compares"></a>
## How it compares

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/showcase/footprint-en-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/showcase/footprint-en-light.svg" />
  <img src="docs/showcase/footprint-en-light.svg" width="100%" alt="MSnip ~3 MB macOS app size comparison, bundle breakdown, and measured idle memory" />
</picture>

MSnip uses Swift and native macOS frameworks with no third-party dependencies. In our [memory tests](docs/MEMORY.md), it used about 15 MB at launch and 23 MB after taking screenshots. The offline OCR helper exits after 25 seconds of inactivity.

| | [macOS built-in](https://msnip.online/en/guides/free-mac-screenshot-tools/) | [Shottr](https://msnip.online/en/vs/shottr/) | [Snipaste](https://msnip.online/en/vs/snipaste-mac/) | [CleanShot X](https://msnip.online/en/vs/cleanshot-x/) | [PixPin](https://msnip.online/en/vs/pixpin/) | **MSnip** |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **Price** | Free | Free / $12 | Free / Pro $8.99+ | $35 (1 yr updates) | Free / ¥80/yr | **Free for personal use** |
| **Size &amp; stack** | Built-in | ~2–3 MB · Swift | ~37 MB · Qt | ~70 MB · Swift | ~280 MB · Qt / ONNX | **~3 MB · Native Swift (0 deps)** |
| **Idle &amp; OCR memory** | System managed | Apple Vision | Bundled model | Cloud sync · Vision | Bundled ONNX | **15 MB launch · 23 MB active · 0% CPU · OCR frees after 25 s** |
| **Scrolling capture** | — | ✓ | — | ✓ vertical + horizontal | ✓ | **✓ vertical + horizontal (bidirectional)** |
| **Screen recording** | ✓ video | — | — | ✓ video + GIF | ✓ video + GIF | **✓ H.264 MP4 + LZ4 GIF, live markup &amp; trim** |
| **Text recognition (OCR)** | via Preview | ✓ | ✓ Pro | ✓ | ✓ | **✓ offline, Table to Markdown / cloud &amp; vision LLM** |
| **QR / barcode scanning** | — | ✓ | — | — | ✓ | **✓ multi-QR floating pills + Wi-Fi password copy** |
| **Screenshot &amp; text translation** | via Preview | — | — | — | ✓ paid (screenshot) | **✓ offline in-place / side-by-side / selection / parallel / replace** |
| **Math to LaTeX** | — | — | — | — | ✓ paid | **✓ basic offline + cloud &amp; vision LLM** |
| **Auto privacy redaction** | — | — | — | — | ✓ | **✓ offline one-click local redaction** |
| **Paste image path in terminals** | — | — | — | — | — | **✓** |

<sub>Compiled from official sites and public macOS installers (Dec 2026, list prices). "—" means not mentioned or unsupported.</sub>

<a id="see-it-in-action"></a>
## Overview

<a href="https://msnip.online/en/"><img src="docs/showcase/bento-en.png" width="100%" alt="MSnip overview: in-place screenshot translation, parallel multi-engine text translation, bidirectional scrolling capture, and multi-QR pills with live tiled watermark" /></a>

<p align="center"><sub><a href="https://msnip.online/en/">Interactive demos</a> · <a href="docs/showcase/README.md">Full gallery</a> · <a href="https://msnip.online/en/guides/mac-scrolling-screenshot/">Scrolling screenshots</a> · <a href="https://msnip.online/en/guides/mac-screenshot-translate/">Screenshot translation</a> · <a href="https://msnip.online/en/guides/">All guides</a></sub></p>

<details>
<summary><b>View all 14 demos</b></summary>
<br/>
<table>
  <tr>
    <td width="50%" valign="top">
      <a id="translate-in-place"></a>
      <b>Translate screenshots in place</b><br/>
      <sub>Press <code>Y</code> to paint Apple offline translation over the original background; hold to compare, or <code>⌥Y</code> for <a href="docs/showcase/translate-side-by-side-en.gif">side-by-side</a>.</sub><br/><br/>
      <a href="docs/showcase/translate-in-place-en.gif"><img src="docs/showcase/translate-in-place-en.gif" width="100%" alt="In-place English screenshot translation"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="input-translate-replace"></a>
      <b>Translate &amp; replace inside inputs</b><br/>
      <sub>Press <code>⌥⇧X</code> in GitHub, Slack, or Mail to translate and replace in place — zero popups, full <code>⌘Z</code> undo.</sub><br/><br/>
      <a href="docs/showcase/input-translate-replace-en.gif"><img src="docs/showcase/input-translate-replace-en.gif" width="100%" alt="In-place input translation and replace"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="selection-translation"></a><a id="editor-selection"></a>
      <b>Selection action bar</b><br/>
      <sub>Highlight text for a customizable PopClip-style bar: translate, search, open links/paths, pin notes or colors, shelve, and append copy. <a href="#selection-button-help">Help?</a></sub><br/><br/>
      <a href="docs/showcase/selection-translate-browser.gif"><img src="docs/showcase/selection-translate-browser.gif" width="100%" alt="Selection action bar in Chrome"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="parallel-translation"></a>
      <b>Parallel multi-engine &amp; polish</b><br/>
      <sub>Compare Apple offline (38 ms) and LLM providers side by side, with drag reordering, session cache, Polish, Fix &amp; Explain.</sub><br/><br/>
      <a href="docs/showcase/stills/parallel-translate-en.png"><img src="docs/showcase/stills/parallel-translate-en.png" width="100%" alt="Parallel multi-engine translation window"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="pin-to-desktop"></a>
      <b>Pin to desktop (Live Text + in-place edit)</b><br/>
      <sub>Float any capture with <code>P</code>: copy text via Live Text, re-annotate in place, zoom, click-through, or <code>⌘-drag</code> out as PNG.</sub><br/><br/>
      <a href="docs/showcase/pin-window-en.gif"><img src="docs/showcase/pin-window-en.gif" width="100%" alt="Desktop pin with Live Text and in-place annotation"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="scrolling-capture"></a>
      <b>Bidirectional scrolling capture</b><br/>
      <sub>Press <code>⌥F</code> and scroll either direction on either axis with live stitched preview. <a href="docs/showcase/outputs/trail-log.png">Full PNG</a></sub><br/><br/>
      <a href="docs/showcase/scrolling-capture.gif"><img src="docs/showcase/scrolling-capture.gif" width="100%" alt="Bidirectional scrolling capture"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="draw-while-recording"></a><a id="record-and-trim"></a>
      <b>Live-ink recording &amp; lossless trim</b><br/>
      <sub>Hardware H.264 MP4 &amp; LZ4 GIF with 8 live annotation tools (persistent or 2.6 s fade) and timeline trimming. <a href="docs/showcase/record-and-trim-en.gif">Trim demo</a></sub><br/><br/>
      <a href="docs/showcase/recording-ink-en.gif"><img src="docs/showcase/recording-ink-en.gif" width="100%" alt="Live annotation while recording"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="top-shelf"></a><a id="open-the-shelf-from-the-menu-bar"></a><a id="image-collage"></a>
      <b>Top Shelf &amp; collage studio</b><br/>
      <sub>Touch the top screen edge (notch-aware), <code>⌘-click</code> captures in order, and assemble grids or strips with backdrops &amp; badges. <a href="docs/showcase/collage-en.gif">Collage demo</a></sub><br/><br/>
      <a href="docs/showcase/top-shelf-en.gif"><img src="docs/showcase/top-shelf-en.gif" width="100%" alt="Top Shelf and image collage"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="one-click-redaction"></a>
      <b>One-click local redaction</b><br/>
      <sub>Mask API keys, emails, phones, and card numbers locally on your Mac while keeping labels readable (<code>⌘Z</code> undo).</sub><br/><br/>
      <a href="docs/showcase/stills/redaction-en.png"><img src="docs/showcase/stills/redaction-en.png" width="100%" alt="One-click local redaction"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="multi-qr-watermark"></a>
      <b>Multi-QR pills &amp; quick watermark</b><br/>
      <sub>Detect multiple QR codes at once with individual action pills, corner radius, and live tiled or badge watermarks.</sub><br/><br/>
      <a href="docs/showcase/stills/multi-qr-watermark-en.png"><img src="docs/showcase/stills/multi-qr-watermark-en.png" width="100%" alt="Multi-QR pills and watermark"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="table-ocr"></a>
      <b>Table OCR to Markdown</b><br/>
      <sub>Press <code>T</code> on any table for offline Apple Vision OCR and one-click Markdown / TSV copy.</sub><br/><br/>
      <a href="docs/showcase/table-ocr-en.gif"><img src="docs/showcase/table-ocr-en.gif" width="100%" alt="Table OCR to Markdown"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="math-to-latex"></a>
      <b>Math to LaTeX</b><br/>
      <sub>Press <code>⇧T</code> on equations for side-by-side original, live MathML/KaTeX preview, and LaTeX source.</sub><br/><br/>
      <a href="docs/showcase/latex-en.gif"><img src="docs/showcase/latex-en.gif" width="100%" alt="Math to LaTeX"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="multi-paragraph-translation"></a><a id="side-by-side-translation"></a>
      <b>Multi-paragraph &amp; side-by-side translation</b><br/>
      <sub>Translate multi-paragraph docs in place while leaving code untouched, or press <code>⌥Y</code> for <a href="docs/showcase/translate-side-by-side-en.gif">dual-pane view</a>.</sub><br/><br/>
      <a href="docs/showcase/translate-en.gif"><img src="docs/showcase/translate-en.gif" width="100%" alt="Multi-paragraph in-place translation"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="find-recent-screenshots-in-the-menu-bar"></a><a id="menu-bar"></a>
      <b>Menu bar recent history</b><br/>
      <sub>Hover <b>Recent Screenshots</b> for thumbnails, timestamps, and dimensions; click to copy back instantly.</sub><br/><br/>
      <a href="docs/showcase/menu-bar-en.gif"><img src="docs/showcase/menu-bar-en.gif" width="100%" alt="Recent screenshots in menu bar"/></a>
    </td>
  </tr>
</table>
</details>

<details>
<summary><b>Preview settings</b></summary>
<br/>
<table>
  <tr>
    <td width="50%" valign="top">
      <a id="msnip-settings-general"></a>
      <b>General</b> · Classic, Frosted &amp; Liquid Glass<br/><br/>
      <img src="docs/msnip-settings-en.png" width="100%" alt="General settings"/>
    </td>
    <td width="50%" valign="top">
      <a id="msnip-settings-shortcuts"></a>
      <b>Shortcuts</b> · Presets, recording &amp; conflict scan<br/><br/>
      <img src="docs/msnip-settings-shortcuts-en.png" width="100%" alt="Shortcuts settings"/>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="msnip-settings-ocr"></a>
      <b>OCR &amp; Translate</b> · Display modes &amp; window placement<br/><br/>
      <img src="docs/msnip-settings-ocr-en.png" width="100%" alt="OCR and Translate settings"/>
    </td>
    <td width="50%" valign="top">
      <a id="msnip-settings-services"></a>
      <b>Services</b> · Apple, Google, DeepL, OpenAI, Ollama &amp; more<br/><br/>
      <img src="docs/msnip-settings-services-en.png" width="100%" alt="Services settings"/>
    </td>
  </tr>
</table>
</details>

<a id="features"></a>
## Features

| Feature | Default shortcuts |
| --- | --- |
| [Capture & annotate](https://msnip.online/en/guides/mac-screenshot-shortcuts/) | `⌥A` selects a region, window, or control. Choose from 12 markup tools or redact sensitive details offline. `⌥W` starts a timer. |
| [Scrolling screenshots](https://msnip.online/en/guides/mac-scrolling-screenshot/) | `⌥F` lets you capture a page vertically or horizontally. Scroll manually or let MSnip scroll for you. |
| [Pins & collages](https://msnip.online/en/guides/mac-pin-screenshot/) | After selecting a region, press `P` to pin it above other windows. Use `⌥Q` to combine images from the shelf. |
| [OCR & LaTeX](https://msnip.online/en/guides/mac-ocr-latex-table/) | `⌥E` extracts text offline or copies a table as Markdown. For LaTeX, select an equation with `⌥A`, then press `⇧T`. |
| [Selection & translate](https://msnip.online/en/guides/mac-selection-translate/) | `⌥D` translates a screenshot, `⌥X` translates selected text, and `⌥⇧X` replaces what you typed. Highlighting text opens a customizable PopClip-style action bar to search, open links or paths, pin notes/colors, shelve, or append/unwrap copy. |
| [Screen recording](https://msnip.online/en/guides/mac-gif-screen-recorder/) | `⌥R` records a GIF or MP4. Draw as you record, then trim the clip. MP4 supports both system and microphone audio. |
| [Paste](https://msnip.online/en/guides/claude-code-paste-image/) | `⌘V` pastes the image in chat, a file in Finder, or a PNG path when using Claude Code or Codex in a terminal. |

<a id="install"></a>
## Direct Download & Permissions

Download the matching ZIP from [GitHub Releases](https://github.com/xy-tuoren/MSnip/releases/latest) (Apple menu › About This Mac):

- `MSnip-v*-macOS-arm64.zip` — Apple silicon (M1 and later, ~3 MB unpacked)
- `MSnip-v*-macOS-x86_64.zip` — Intel Macs (~4–5 MB unpacked)

Unzip and drag **MSnip.app** into Applications. Because browser-downloaded builds are not Apple-notarized yet, run `xattr -cr /Applications/MSnip.app` once if macOS blocks first launch. Future updates install in-app with one click (SHA-256 and signature verified).

> [!IMPORTANT]
> Official distribution channels are GitHub Releases and Homebrew only. MSnip is free for personal use.

**Requirements & permissions**: macOS 14 Sonoma or later (Apple offline translation requires macOS 15+). **Screen Recording** is required; **Accessibility** is optional (enables UI-control snapping, scrolling auto-scroll, selection action bar, in-place paste-back, IDE terminal detection, and hotkey conflict takeover).

<details>
<summary><b>Build from source (optional)</b></summary>

Requires Xcode Command Line Tools (`xcode-select --install`):

```bash
git clone https://github.com/xy-tuoren/MSnip.git
cd MSnip
bash scripts/install.sh --rebuild
```

Run `bash scripts/setup-cert.sh` once to create a persistent local signing certificate so rebuilds keep your permissions.

</details>

<a id="faq"></a>
## FAQ

<details>
<summary><strong>macOS says the app is damaged or from an unidentified developer</strong></summary>

Browser-downloaded builds are not Apple-notarized yet, so macOS adds a quarantine flag. Run `xattr -cr /Applications/MSnip.app` once to open normally. Homebrew installs and builds from source skip this automatically, and everyday updates preserve your permissions.

</details>

<a id="selection-button-help"></a>
<details>
<summary><strong>Why doesn’t the selection action bar appear in some apps or webpages?</strong></summary>

1. Enable MSnip in **System Settings › Privacy & Security › Accessibility**, then turn on **Show action bar on text selection** in **Settings › OCR & Translate**.
2. Drag across text or double-click a word, then release (if only **Open Link** or **Open Path** is enabled, the bar appears only for matching selections).
3. Some apps do not expose selections to Accessibility (password fields are always skipped). Press `⌥X` to open the translation window and paste manually, or `⌥D` for images and scans. While the bar is visible, press `Control` twice for keyboard navigation.

</details>

<details>
<summary><strong>Does it go online, upload screenshots, or collect data?</strong></summary>

No account, no analytics, and captures stay on your Mac by default. Network access happens only when you invoke an online feature:

- **Online translation, AI polish/explain, cloud OCR, or cloud LaTeX**: sends only the selected text or image to the provider you chose.
- **Search / Open Link** on the selection bar: opens your chosen search engine or URL in your default browser only when clicked.
- **Math preview & update check**: loads a pinned, integrity-checked KaTeX script from jsDelivr (falls back to offline MathML), and checks GitHub Releases on demand with ETag reuse (no idle polling).

Local logs in `~/Library/Logs/MSnip` (~1 MB max) exclude screenshots, text, and keys, and are exported only when you click **Copy Diagnostics**.

</details>

<details>
<summary><strong>Will shortcuts conflict with Snipaste or PixPin?</strong></summary>

Open **Settings › Shortcuts** to scan for conflicts and let MSnip take priority, switch among 4 built-in presets, or record custom shortcuts.

</details>

<details>
<summary><strong>How is it only ~3 MB, and why does Activity Monitor show more than 15 MB?</strong></summary>

MSnip uses only built-in macOS frameworks, compiles with `-Osize`, LLVM Outliner, symbol stripping, procedural ~40 KB icon, and ~45 KB LZMA-compressed localization (enforced by CI). It launches at ~15 MB; the first time each window or tool opens, macOS builds font, icon, and color caches (~23 MB after captures, 51–62 MB after using every feature, flat on repeated use, 0 leaks). See the [full memory report](docs/MEMORY.md).

</details>

<details>
<summary><strong>Automation, architecture &amp; benchmarks (Raycast / URL Scheme / building)</strong></summary>

#### URL Scheme &amp; CLI triggers

Works with Raycast, Alfred, Shortcuts, and scripts (external capture triggers always open the interactive overlay):

```bash
open "msnip://capture"     # also translate, ocr, silent-ocr, shelf, long, record, pin, settings
# Or trigger a running instance: MSnip --enter=ocr|shelf|long|video|pin
```

#### Architecture &amp; build commands

Zero third-party dependencies: UI-free algorithms live in `MSnipCore` and AppKit UI lives in `MSnip`. CI enforces `≤ 800` lines per file and runs **3,580+ unit test assertions**.

```bash
swift build                          # compile check
swift run MSnipTests                 # run all unit tests
bash scripts/bundle.sh               # package current architecture (arm64 ~3 MB unpacked)
bash scripts/bundle.sh --arch x86_64 # cross-compile Intel build (~4–5 MB unpacked)
```

| Item | Value | Notes |
| :--- | :--- | :--- |
| Apple silicon app (`arm64`) | ~3 MB (~1.9 MB zipped) | ~96% stripped Mach-O; enforced by CI size gate |
| Intel app (`x86_64`) | ~4–5 MB (~2.4 MB zipped) | enforced by CI size gate |
| Bundled resources | Icon ~40 KB · LZMA l10n ~45 KB | procedural icon + indexed/compressed localization |
| Launch / active RAM &amp; CPU | 15 MB / ~23 MB / 0.0% idle CPU | 51–62 MB after all features; `leaks` 0; OCR helper exits after 25 s |
| Capture overlay refresh | follows display | up to 120 Hz on ProMotion |

</details>

## Feedback & License

- Found a bug or have an idea? [Open an issue](https://github.com/xy-tuoren/MSnip/issues) (attaching **Settings › General › Copy Diagnostics** helps a lot).
- Thanks to the [LINUX DO](https://linux.do/) community for feedback and suggestions, and to the native macOS tools that inspired MSnip.
- **License**: [PolyForm Noncommercial License 1.0.0](LICENSE) (`PolyForm-Noncommercial-1.0.0`, source-available) — free for personal, research, and noncommercial use; commercial use or redistribution requires written permission.

## Support MSnip

If you find MSnip helpful, you can contribute any amount via [Ko-fi](https://ko-fi.com/xyworks) (cards &amp; PayPal), WeChat Pay, or Alipay. Thank you for your support!

Contributions help cover the $99 annual Apple Developer Program fee. This lets me sign MSnip with a Developer ID and have Apple notarize it, making installation and updates easier.

Contributions are entirely optional. All features are available whether you contribute or not.

<p align="center">
  <a href="https://ko-fi.com/xyworks"><img src="https://img.shields.io/badge/Support_on_Ko--fi-FF5E5B?style=for-the-badge&logo=ko-fi&logoColor=white" alt="Support on Ko-fi"></a>
</p>

<details>
<summary>WeChat Pay / Alipay</summary>

<p align="center">
  <img src="docs/wechat-pay.jpg" width="280" alt="WeChat Pay QR code to support MSnip">
  <img src="docs/alipay.jpg" width="254" alt="Alipay QR code to support MSnip">
</p>

</details>

## Star History

<a href="https://www.star-history.com/#xy-tuoren/MSnip&amp;Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=xy-tuoren/MSnip&amp;type=Date&amp;theme=dark">
    <img src="https://api.star-history.com/svg?repos=xy-tuoren/MSnip&amp;type=Date" alt="MSnip’s GitHub star count over time">
  </picture>
</a>

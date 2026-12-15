<div align="center">

<img src="docs/msnip-icon.png" width="112" alt="MSnip icon">

# MSnip

**A ~3 MB pure-native Swift alternative to CleanShot X & Shottr for macOS**

Screenshots & annotation · Pin to desktop · Scrolling capture · GIF / MP4 recording · Offline OCR & LaTeX · In-place & selection translation<br/>
Native macOS 26/27 Liquid Glass · Dynamic Island–aware shelf · Zero third-party dependencies · 0% idle CPU · Free for personal use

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

[**🌐 Website**](https://msnip.online/en/) · [**⬇️ Install**](#quick-install) · [Compare](#how-it-compares) · [In action](#see-it-in-action) · [Features](#features) · [FAQ](#faq) · [简体中文](README_ZH.md)

</div>

<br/>

[![Press ⌥A to snap accurately across editor panels, mark the error with a box and arrow, auto-redact API keys and email offline, translate in place, and paste the PNG file path straight into Terminal](docs/showcase/hero-en.gif)](docs/showcase/README.md)

<p align="center"><sub>8-second workflow: <code>⌥A</code> smart panel snap → box &amp; arrow markup → one-click offline redaction of API key &amp; email → in-place offline translation → <code>⌘V</code> in Terminal pastes the PNG path for Claude Code / Codex (chat apps &amp; docs receive the image). <a href="docs/showcase/README.md">More workflows</a></sub></p>

<a id="quick-install"></a>
## Quick Install

```bash
brew tap xy-tuoren/msnip https://github.com/xy-tuoren/MSnip
brew install --cask xy-tuoren/msnip/msnip
```

<sub>Recommended — picks Apple silicon or Intel automatically and skips macOS quarantine prompts. Prefer a ZIP? Download from <a href="https://github.com/xy-tuoren/MSnip/releases/latest">GitHub Releases</a> (see <a href="#install">full install &amp; permissions guide</a>).</sub>

<a id="how-it-compares"></a>
## How it compares

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/showcase/footprint-en-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/showcase/footprint-en-light.svg" />
  <img src="docs/showcase/footprint-en-light.svg" width="100%" alt="MSnip ~3 MB macOS app size comparison, bundle breakdown, and measured idle memory" />
</picture>

MSnip has no third-party dependencies. It relies only on built-in macOS frameworks (AppKit, ScreenCaptureKit, Vision, VideoToolbox, Accelerate, Translation), without bundling Electron, Qt, ONNX, or `ffmpeg`. On Apple silicon (arm64), the unpacked app is around 3 MB (~2 MB zipped): almost all of it is the stripped executable (~96%), plus ~40 KB for the generated icon, ~45 KB of LZMA-compressed localization data (the English table and the Traditional Chinese conversion rules), and ~25 KB for metadata and signature.

Release builds use `-Osize`, LLVM Outliner, and symbol stripping, with a size check on every local build and CI run. It starts at about 15 MB of physical memory and stays around 23 MB after everyday captures, at 0% CPU with no background polling. macOS builds font, icon, and color caches the first time each feature is used; after using each feature it measured 51–62 MB, with no growth on repeated use and zero leaks ([memory report](docs/MEMORY.md)). Full-screen bitmaps and temporary buffers are freed as soon as a capture, scroll stitch, or recording ends, and windows such as Settings, Collage, OCR, Math, and the Permission Guide are released when closed. Offline Vision OCR, QR detection, and redaction run in an on-demand helper process. The helper uses 50–140 MB while recognizing, depending on the region size, and exits after 25 seconds of idle time, returning all of it to macOS. MP4 recordings use hardware H.264, and long GIFs stream to disk with LZ4 instead of growing in memory.

> Basic capture, markup, and desktop pins are common across most tools, so the table below compares size, memory, and key capabilities (compiled from official sites and public macOS installers in December 2026 at list prices; "—" means not mentioned or unsupported; please [open an issue](https://github.com/xy-tuoren/MSnip/issues) if anything is out of date).

| | macOS built-in | Shottr | Snipaste | CleanShot X | PixPin | **MSnip** |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **Price** | Free | Free / $12 | Free / Pro $8.99+ | $35 (1 yr updates) | Free / ¥80/yr | **Free for personal use** |
| **Size &amp; stack** | Built-in | ~2–3 MB · Swift | ~37 MB · Qt | ~70 MB · Swift | ~280 MB · Qt / ONNX | **~3 MB · Native Swift (0 deps)** |
| **Idle &amp; OCR memory** | System managed | Apple Vision | Bundled model | Cloud sync · Vision | Bundled ONNX | **15 MB at launch · 23 MB after captures · 0% CPU; no growth on repeated use; OCR exits after 25 s** |
| **Scrolling capture** | — | ✓ | — | ✓ vertical + horizontal | ✓ | **✓ vertical + horizontal (bidirectional)** |
| **Screen recording** | ✓ video | — | — | ✓ video + GIF | ✓ video + GIF | **✓ H.264 MP4 + LZ4 GIF, live markup &amp; trim** |
| **Text recognition (OCR)** | after opening in Preview | ✓ | ✓ Pro | ✓ | ✓ | **✓ offline, Table to Markdown / cloud &amp; vision LLM** |
| **QR / barcode scanning** | — | ✓ | — | — | ✓ | **✓ multi-QR floating pills + Wi-Fi password copy** |
| **Screenshot &amp; text translation** | after opening in Preview | — | — | — | ✓ paid (screenshot) | **✓ offline in-place / side-by-side / selection / parallel / replace** |
| **Math to LaTeX** | — | — | — | — | ✓ paid | **✓ basic offline + cloud &amp; vision LLM** |
| **Detect and redact sensitive info** | — | — | — | — | ✓ | **✓ offline one-click local redaction** |
| **Paste image path in terminals** | — | — | — | — | — | **✓** |

- **Which one fits**: macOS built-in or Snipaste works well for basic captures and pins; Shottr fits minimal pixel measuring and quick markup; CleanShot X adds cloud hosting and share links; Snipaste and PixPin cover both Windows and Mac. If you want captures, pins, watermarks, offline translation, scrolling capture, recording, OCR, QR scanning, LaTeX, local redaction, and terminal image-path pasting together in one ~3 MB native app with no plugins and no account, MSnip is built for that.

<a id="see-it-in-action"></a>
## See it in action

Recorded on macOS using [msnip.online](https://msnip.online/en/) plus sample code and config files. [Full bilingual gallery](docs/showcase/README.md) · [Download the 7 translation clips (MP4s in a ZIP)](docs/showcase/outputs/translation-clips.zip?raw=true)

[Step-by-step guides](https://msnip.online/en/guides/) · [Scrolling screenshots on Mac](https://msnip.online/en/guides/mac-scrolling-screenshot/) · [Translate a screenshot](https://msnip.online/en/guides/mac-screenshot-translate/) · [Paste screenshots into Claude Code or Codex CLI](https://msnip.online/en/guides/claude-code-paste-image/)

### Everyday tools

<table>
  <tr>
    <td width="50%" valign="top">
      <a id="one-click-redaction"></a>
      <b>One-click local redaction</b><br/>
      <sub>Select <code>cat .env</code> output and click Redact: API keys, emails, phone and card numbers are pixelated locally while variable names stay readable (<code>⌘Z</code> to undo).</sub><br/><br/>
      <a href="docs/showcase/stills/redaction-en.png"><img src="docs/showcase/stills/redaction-en.png" width="100%" alt="The API key, email address and phone number in a terminal's .env output are pixelated"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="multi-qr-watermark"></a>
      <b>Multi-QR pills &amp; quick watermark</b><br/>
      <sub>Frame multiple QR codes to get a compact pill above each code to open links or copy Wi-Fi credentials; the three side buttons handle corners, watermarks, and window snapping.</sub><br/><br/>
      <a href="docs/showcase/stills/multi-qr-watermark-en.png"><img src="docs/showcase/stills/multi-qr-watermark-en.png" width="100%" alt="Two QR codes detected simultaneously with centered pills above each code and a live tiled watermark"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="table-ocr"></a>
      <b>Table OCR to Markdown</b><br/>
      <sub>Select a table, press <code>T</code> for offline Apple Vision OCR, then click <b>Copy Table</b> to paste clean Markdown or TSV rows and columns.</sub><br/><br/>
      <a href="docs/showcase/table-ocr-en.gif"><img src="docs/showcase/table-ocr-en.gif" width="100%" alt="Selecting a shortcuts table and pressing T extracts all rows offline with a one-click Copy Table button"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="math-to-latex"></a>
      <b>Math to LaTeX</b><br/>
      <sub>Select an equation and press <code>⇧T</code>. Compare the original on the left against the live preview and LaTeX source on the right, then copy.</sub><br/><br/>
      <a href="docs/showcase/latex-en.gif"><img src="docs/showcase/latex-en.gif" width="100%" alt="Select the softmax equation and press ⇧T: the result window shows the original, a rendered preview and the LaTeX source"/></a>
    </td>
  </tr>
</table>

### Offline &amp; multi-engine translation

<table>
  <tr>
    <td width="50%" valign="top">
      <a id="translate-in-place"></a>
      <b>Translate screenshots in place</b><br/>
      <sub>Select foreign text and press <code>Y</code> to paint Apple offline translation over the original background; hold to compare, or press <code>⌥Y</code> for <a href="docs/showcase/translate-side-by-side-en.gif">side-by-side view</a>.</sub><br/><br/>
      <a href="docs/showcase/translate-in-place-en.gif"><img src="docs/showcase/translate-in-place-en.gif" width="100%" alt="Selecting the Chinese FAQ on msnip.online and pressing Y translates it cleanly into English right in place"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="input-translate-replace"></a>
      <b>Translate &amp; replace inside inputs</b><br/>
      <sub>Type in GitHub, Slack, Mail or any focused text field and press <code>⌥⇧X</code> to translate and replace right in place — zero popups, full <code>⌘Z</code> undo, clipboard untouched.</sub><br/><br/>
      <a href="docs/showcase/input-translate-replace-en.gif"><img src="docs/showcase/input-translate-replace-en.gif" width="100%" alt="Pressing ⌥⇧X inside a GitHub PR comment box translates and replaces the draft in place with Apple offline translation"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="selection-translation"></a>
      <b>Floating selection translate button</b><br/>
      <sub>Drag across a sentence in Chrome or any editor and click the floating icon beside the cursor for instant Apple offline translation and <code>⌥↩</code> paste back. <a href="#selection-button-help">Button missing?</a></sub><br/><br/>
      <a href="docs/showcase/selection-translate-browser.webp"><img src="docs/showcase/selection-translate-browser.webp" width="100%" alt="Selecting a sentence in Chrome and clicking the floating button beside the cursor opens the offline translation popup"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="parallel-translation"></a>
      <b>Parallel multi-engine translation &amp; polish</b><br/>
      <sub>Press <code>⌥X</code> or click the floating button to compare Apple offline (38 ms) and DeepSeek side by side, with Polish, Fix, Explain, dictionary lookup, and TTS.</sub><br/><br/>
      <a href="docs/showcase/stills/parallel-translate-en.png"><img src="docs/showcase/stills/parallel-translate-en.png" width="100%" alt="Dark-mode text translation window comparing Apple Translation (38 ms) and DeepSeek (310 ms) side by side with Translate, Polish, Fix, Explain and Paste Back"/></a>
    </td>
  </tr>
</table>

### Pins, scrolling capture, recording &amp; Shelf

<table>
  <tr>
    <td width="50%" valign="top">
      <a id="pin-to-desktop"></a>
      <b>Pin to desktop (Live Text copy + in-place edit)</b><br/>
      <sub>Press <code>P</code> to float any capture above all windows: drag-select and copy text directly inside the pin, click <code>✎</code> on the floating bar to add or revise annotations in place, plus zoom, click-through, and <code>⌘-drag</code> out as PNG.</sub><br/><br/>
      <a href="docs/showcase/pin-window-en.gif"><img src="docs/showcase/pin-window-en.gif" width="100%" alt="A dark API release card pinned above Release Notes: selecting and copying the endpoint URL via Live Text, then clicking Annotate on the external hover bar to draw a red box and arrow in place"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="scrolling-capture"></a>
      <b>Bidirectional scrolling capture</b><br/>
      <sub>Press <code>⌥F</code>, select the scrolling area, then scroll in either direction on either axis. The preview tracks your position. <a href="docs/showcase/outputs/trail-log.png">Full 832 × 1688 PNG</a></sub><br/><br/>
      <a href="docs/showcase/scrolling-capture.webp"><img src="docs/showcase/scrolling-capture.webp" width="100%" alt="The field log scrolls to station 18 as the preview grows, followed by the exported image"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="draw-while-recording"></a>
      <b>Draw while recording</b><br/>
      <sub>Hardware H.264 MP4 and LZ4 disk-streamed GIF with 8 live annotation tools (persistent or 2.6 s fade) baked into the video, plus <a href="docs/showcase/record-and-trim-en.webp">lossless trimming</a>. <a href="docs/showcase/outputs/swatch-recording-en.mp4?raw=true">Trimmed MP4</a></sub><br/><br/>
      <a href="docs/showcase/recording-ink-en.webp"><img src="docs/showcase/recording-ink-en.webp" width="100%" alt="The recording pen circles the Indigo hex code, then the exported MP4 plays back the same stroke"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="top-shelf"></a><a id="open-the-shelf-from-the-menu-bar"></a>
      <b>Top Shelf &amp; image collage</b><br/>
      <sub>Move the pointer to the top screen edge to slide down the Shelf, <code>⌘-click</code> cards in order, and open Collage Studio in one click. <a href="docs/showcase/outputs/coast-atlas-en.png">Finished atlas</a></sub><br/><br/>
      <a href="docs/showcase/top-shelf-en.gif"><img src="docs/showcase/top-shelf-en.gif" width="100%" alt="The Shelf slides down from the top edge, four map cards receive numbered badges via ⌘-click, and clicking Collage (4) opens Collage Studio"/></a>
    </td>
  </tr>
</table>

<details>
<summary><b>More workflows (Multi-paragraph in-place · Side-by-side translation · Record &amp; trim · Collage studio · Menu bar history)</b></summary>
<br/>
<table>
  <tr>
    <td width="50%" valign="top">
      <a id="multi-paragraph-translation"></a>
      <b>Multi-paragraph in-place translation</b><br/>
      <sub>Select multi-paragraph docs and press <code>Y</code> to paint translations over the original background while leaving code untouched; hold to compare.</sub><br/><br/>
      <a href="docs/showcase/translate-en.gif"><img src="docs/showcase/translate-en.gif" width="100%" alt="Selecting a multi-paragraph API guide and pressing Y translates it cleanly in place while holding peeks back at the original"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="side-by-side-translation"></a>
      <b>Translate a screenshot side by side</b><br/>
      <sub>Press <code>⌥Y</code> after selecting to open the dual-pane window: original image with Live Text on the left, source and translation on the right.</sub><br/><br/>
      <a href="docs/showcase/translate-side-by-side-en.gif"><img src="docs/showcase/translate-side-by-side-en.gif" width="100%" alt="MSnip dual-pane Text and Translation window showing the original image on the left and Apple offline English translation on the right"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="record-and-trim"></a>
      <b>Record and trim</b><br/>
      <sub>Press <code>⌥R</code> to record swatch changes, click the scissors to drag timeline handles and export MP4. <a href="docs/showcase/recording-test.zip?raw=true">Test page ZIP</a> · <a href="docs/showcase/outputs/swatch-recording-en.mp4?raw=true">Trimmed MP4</a></sub><br/><br/>
      <a href="docs/showcase/record-and-trim-en.webp"><img src="docs/showcase/record-and-trim-en.webp" width="100%" alt="MSnip records the card changing from Moss to Copper to Indigo, then trims both ends on the timeline"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="image-collage"></a>
      <b>Image collage studio</b><br/>
      <sub>Row, column or 2–4 column grid with aspect presets, spacing, gradient backdrops, shadows, badges, watermarks and 0.25–2× scaling. <a href="docs/showcase/outputs/coast-atlas-en.png">Finished PNG</a></sub><br/><br/>
      <a href="docs/showcase/collage-en.gif"><img src="docs/showcase/collage-en.gif" width="100%" alt="MSnip Collage Studio switching four coastal maps from row to 2-column grid with Aurora gradient backdrop, step badges, corner watermark, and one-click copy"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="find-recent-screenshots-in-the-menu-bar"></a><a id="menu-bar"></a>
      <b>Find recent screenshots in the menu bar</b><br/>
      <sub>Hover over <b>Recent Screenshots</b> to preview thumbnails, timestamps and pixel dimensions; click one to copy it.</sub><br/><br/>
      <a href="docs/showcase/menu-bar-en.webp"><img src="docs/showcase/menu-bar-en.webp" width="100%" alt="The pointer moves from Translate Text / Selection to Recent Screenshots, revealing three map thumbnails, timestamps and dimensions"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="editor-selection"></a>
      <b>Editor selection translation</b><br/>
      <sub>Highlight text in TextEdit or your editor and click the floating button beside the cursor to translate offline without touching your clipboard.</sub><br/><br/>
      <a href="docs/showcase/selection-translate-en.webp"><img src="docs/showcase/selection-translate-en.webp" width="100%" alt="Selecting a sentence in TextEdit and clicking the floating button opens the offline translation popup"/></a>
    </td>
  </tr>
</table>
</details>

<details>
<summary><b>Preview Settings window (General · Shortcuts · OCR &amp; Translate · Services)</b></summary>
<br/>
<table>
  <tr>
    <td width="50%" valign="top">
      <a id="msnip-settings-general"></a>
      <b>General</b> · Permissions, appearance and save location<br/><br/>
      <img src="docs/msnip-settings-en.png" width="100%" alt="General settings in light mode, showing Screen Recording and Accessibility permissions above appearance and save location"/>
    </td>
    <td width="50%" valign="top">
      <a id="msnip-settings-shortcuts"></a>
      <b>Shortcuts</b> · Global keys, in-capture keys and presets<br/><br/>
      <img src="docs/msnip-settings-shortcuts-en.png" width="100%" alt="Shortcuts settings in light mode, showing the shortcut preset, Global and In Capture tabs and shortcuts grouped by task"/>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="msnip-settings-ocr"></a>
      <b>OCR &amp; Translate</b> · Screenshot display and the floating button<br/><br/>
      <img src="docs/msnip-settings-ocr-en.png" width="100%" alt="OCR &amp; Translate settings in light mode, showing In Place and Side by Side modes and the enabled floating button setting"/>
    </td>
    <td width="50%" valign="top">
      <a id="msnip-settings-services"></a>
      <b>Services</b> · Apple Translation and offline languages<br/><br/>
      <img src="docs/msnip-settings-services-en.png" width="100%" alt="Services settings in light mode, showing Apple Translation in use and the Chinese–English offline model ready"/>
    </td>
  </tr>
</table>
</details>

## Install

### Homebrew (recommended — picks the right chip &amp; skips quarantine prompts)

```bash
brew tap xy-tuoren/msnip https://github.com/xy-tuoren/MSnip
brew install --cask xy-tuoren/msnip/msnip
```

Upgrade later with `brew upgrade --cask msnip` (on Homebrew 7+, if an upgrade complains about an untrusted tap, run `brew trust xy-tuoren/msnip` once).

### Direct download

Download from [Releases](https://github.com/xy-tuoren/MSnip/releases/latest) (check Apple menu › About This Mac: "Apple M…" means Apple silicon, "Intel" means Intel):

- `MSnip-v*-macOS-arm64.zip`: Apple silicon (M1 and later, ~3 MB unpacked)
- `MSnip-v*-macOS-x86_64.zip`: Intel Macs (~4–5 MB unpacked)

Unzip and drag into Applications. Because the app is not notarized by Apple yet, if macOS says it is damaged or from an unidentified developer on first launch, run `xattr -cr /Applications/MSnip.app` once. Future updates can be installed directly in-app with one click from the menu bar or Settings (with SHA-256 and signature verification), without re-downloading in a browser or running `xattr` again.

> [!IMPORTANT]
> The only official sources are GitHub Releases and Homebrew. MSnip is free for personal use; if you paid for it anywhere, ask the seller for a refund.

**Requirements &amp; permissions**: macOS 14 Sonoma or later on Apple silicon or Intel (Apple offline translation requires macOS 15+). **Screen Recording** is required; **Accessibility** is optional. It enables control-level snapping, auto-scroll and dragging inside a scrolling capture selection, priority over conflicting shortcuts, detecting IDE terminals, and grabbing selected text and pasting translations back for text translation. It also lets `Esc` and other keys work in scrolling capture, delayed capture, recording and the shelf while another app is in front, and closes an open menu after you capture it. Without it, these features are unavailable; capturing, pinning, recording and OCR still work. UI supports English, 简体中文 and 繁體中文.

<details>
<summary><b>Build from source (optional)</b></summary>

Requires the Xcode Command Line Tools (`xcode-select --install`):

```bash
git clone https://github.com/xy-tuoren/MSnip.git
cd MSnip
bash scripts/install.sh --rebuild
```

If you rebuild often, run `bash scripts/setup-cert.sh` once to create a persistent local signing certificate so updates keep your Screen Recording and Accessibility permissions.

</details>

## Features

MSnip lives in the menu bar and stays out of the Dock, with zero third-party dependencies, 0% idle CPU, and immediate cleanup of full-screen bitmaps and temporary buffers after each session.

- **Context-aware paste for AI terminals**: copy a capture and press `⌘V` in a supported terminal (including IDE terminals) to paste a temporary PNG path for Claude Code or Codex; in chat apps, browsers and Finder, `⌘V` pastes the image or file as expected.
- **Smart snapping & capture modes** (`⌥A` to select, click to lock, double-click to copy):
  - **Smart snapping**: detects the Dock, menu bar, windows, UI controls and visually closed cards while ignoring invisible web / Electron wrapper layers. While the pointer stays inside the highlighted box, it does not jump to a larger box around it. Scroll or press `[` `]` to switch between control, region, window and full screen, or press `F` to align to the window underneath. You can turn snapping off in Settings › General, or press `U` while capturing to turn it off for that capture;
  - **Single window / delayed / full screen**: `⇧↩` exports a window with its native transparent macOS shadow; `⌥W` (1–60 s countdown ring, click to snap immediately) captures context menus and hover states; `⌥S` captures the current display (copy, save or both);
  - **Styling & export**: a compact 3-button right-edge pill adjusts corner radius (`B`), quick watermark (`J` — corner badge or tiled diagonal with optional date, scroll for size and `⌥-scroll` for opacity, off by default while remembering your text across captures and Collage) and window alignment (`F`); exports PNG / JPG / HEIC / AVIF / BMP / TIFF with optional 1× Retina downscaling, filename templates (`MSnip-{date}-{time}-{w}x{h}`), and a bottom-right quick preview card on save or recording finish.
- **12 annotation tools & one-click privacy redaction**:
  - Rectangle, ellipse, arrow, line, pen, highlighter, auto-incrementing steps `①②③`, mosaic, Gaussian blur, spotlight, text (plain or capsule) and segment eraser, with handle editing, `⌘C`/`⌘V`, `⌘D` duplicate-in-place and 100-level undo / redo;
  - **Local redaction**: detects API keys / JWTs, emails, phone numbers, 18-digit ID numbers, IPv4 addresses and card numbers on your Mac and masks them in one click (`⌘Z` to undo).
- **Desktop pins, Top Shelf & Collage studio**:
  - **Pins** (`P` / `⌥T`): 8-way resize, glowing border, Live Text selection, `⌘-drag` out as `.png`, `P` click-through, magnetic edge snapping across pins, plus in-place markup, crop and rotation;
  - **Top Shelf** (touch the top screen edge / drag files there / `⌥Q`): holds recent captures, recordings, files and clipboard text notes with click-to-copy, ordered `⌘-click` multi-select and drag-out sharing;
  - **Image collage**: combine images horizontally, vertically or in a 2–4 column grid with aspect presets, spacing, corners, shadow, backdrop (including transparent, gradients and custom colors), badges, watermark, export scaling and direct canvas markup.
- **Scrolling capture & GIF / MP4 recording**:
  - **Scrolling capture** (`⌥F` or `L`) stitches in both directions. Before scrolling, drag the top badge to move the selection or drag an edge or corner to resize it. With Accessibility enabled, you can also drag inside the selection. The first scroll or starting auto-scroll locks the selection. Click the direction button to switch between vertical and horizontal capture. Scroll manually to take over from auto-scroll. Stop partway to keep the selection boundary. At a confirmed page edge, MSnip includes adjacent content that scrolled with the selection. In a multi-pane window, select only the scrolling pane to avoid repeating a fixed sidebar. The preview tracks your position. Press `⌘Z` to undo the last segment. A thin line marks each gap between verified sections. The line disappears when the missing content is captured.
  - **Area recording** (`⌥R` or `V`): hardware H.264 MP4 (Standard / HD / Original Retina 1:1, at 30 / 60 fps or display refresh rate) with system audio, click ripples, shortcut badges, **8 live recording annotation tools (pen, highlighter, arrow, rectangle, ellipse, step counter, capsule text and spotlight + 2.6 s laser auto-fade & undo/redo)**, and lossless start/end trimming; GIF in Light / Standard / HD streamed to disk via LZ4 so long clips stay light on RAM.
- **OCR, translation & math to LaTeX** (`⌥E` / `⌥D`):
  - **Selection & text translation** (default `⌥X`): drag to select text or double-click a word in a supported app or webpage, then click the floating button (right-click it to turn it off). You can also press `⌥X` with text selected, or type into the popup when there is no selection. Pick or swap languages, compare services, look up and hear a word, or ask an LLM to polish, correct or explain the text; `⌥↩` pastes the finished translation back;
  - **Translation**: paragraph-level in-place translation (hold mouse to view original, `⇧↩` copies the translated text) and streaming side-by-side view; result windows close after you copy with a button or `⌘↩` (OCR / translation windows stay open when pinned); Apple offline translation on macOS 15+, LLMs over OpenAI Chat / Responses, Anthropic Messages and Gemini protocols (DeepSeek, Zhipu, Qwen, Doubao, Kimi, Ollama and custom relays with primary / fallback failover), plus Tencent, Baidu, Youdao and DeepL; API keys can be stored in the macOS Keychain, and fetched model lists are saved so you can pick a model from a dropdown later;
  - **OCR & QR scanning**: auto (default: small areas are copied silently; large areas, scrolling captures and long results open side by side), silent copy, or side-by-side view. Captures, scrolling captures, pins, Quick Access and the Shelf all follow this setting, and `⌥` switches to the other mode. Very long scrolling captures are recognized in overlapping strips. Engines: Apple offline OCR, vision LLMs, Baidu, Tencent, Youdao or custom HTTP endpoints (Umi-OCR / PaddleOCR / RapidOCR), including table-to-Markdown / TSV. Selections containing QR codes or barcodes highlight each code in place with its own compact pill centered directly above it (direct link open, one-click copy, Wi-Fi password extraction, and simultaneous multi-QR support); pinned images also support right-click QR scanning;
  - **Math**: vision LLMs, SimpleTex, Mathpix or basic offline symbol recognition, previewed instantly with offline MathML and typeset with KaTeX when online.
- **Shortcuts & conflict takeover**: 4 built-in global presets (Left-hand `⌥A` / `⌥S` by default, plus Number keys, F-keys and Classic), with custom recording, conflict scanning and priority takeover in Settings › Shortcuts.

## FAQ

<details>
<summary><strong>macOS says the app is damaged or from an unidentified developer</strong></summary>

The app is not notarized by Apple yet, so macOS quarantines files downloaded in a browser. Run `xattr -cr /Applications/MSnip.app` once and it opens normally. Homebrew installs and builds from source don't hit this.

</details>

<details>
<summary><strong>Do I need to grant Screen Recording and Accessibility again after updating?</strong></summary>

Everyday use and restarts keep your permissions. If you rebuild from source often, run `bash scripts/setup-cert.sh` once to create a persistent local certificate; after that, `bash scripts/install.sh --rebuild` updates never need re-granting.

</details>

<a id="selection-button-help"></a>
<details>
<summary><strong>Why doesn’t the floating translate button appear in some apps or webpages?</strong></summary>

1. Allow MSnip in macOS **System Settings › Privacy & Security › Accessibility**, then turn on **Show floating button on text selection** in **MSnip Settings › OCR & Translate**. [Settings screenshot](docs/msnip-settings-ocr-en.png)
2. Drag across some text or double-click a word, then release the mouse. Try the gesture in TextEdit first, then on a webpage. [TextEdit recording](docs/showcase/selection-translate-en.webp) · [Chrome recording (Chinese UI)](docs/showcase/selection-translate-browser.webp)
3. The button reads the selection through Accessibility and leaves the clipboard alone. Some apps allow copying but don’t expose their selection to Accessibility. With the text still selected, press `⌥X` to let MSnip briefly copy it and restore the clipboard if needed. In a remote desktop or virtual machine, MSnip doesn’t simulate keystrokes; copy the text there first, then paste it into the translation window. MSnip skips password fields and password managers. For an image or scanned page, press `⌥D` and select the area to translate.

</details>

<details>
<summary><strong>Does it go online, upload screenshots or collect data?</strong></summary>

It never uploads screenshots or collects data. MSnip has no account and no analytics. Capturing, annotating, redacting, Apple offline OCR, QR scanning, scrolling capture, recording and Apple offline translation all run on your Mac. It only makes network requests in three cases:

- when you configure or explicitly switch to an online/cloud translation service (including the built-in key-free Google Translate), OCR, or math service in Settings › Services and use it, requests go straight to that endpoint;
- when you open the math result window, it downloads a pinned, integrity-checked KaTeX script from jsDelivr to typeset formulas, without uploading anything; offline, it falls back to built-in MathML;
- to check for and install updates: only when you open Settings, click the version badge at the top left of Settings, or open the menu bar menu more than 10 minutes after the last check does it read the latest public version number from GitHub (reusing ETag for 304 when unchanged), sending nothing but the MSnip version — no background polling while idle in the menu bar. When a new version is out, the top-left version badge lights up and "Update to …" appears at the top of the menu; only when you explicitly click Update does it re-check the latest version if cached over 30 seconds, then download the matching architecture zip from GitHub Releases, verify its SHA-256 digest and code signature locally, replace the app, and relaunch (Homebrew installs continue to use `brew upgrade --cask msnip`).

To help with troubleshooting, MSnip keeps a local event and error-code log in `~/Library/Logs/MSnip` (no screenshots, recognized or translated text, keys or endpoints; about 1 MB at most). It only leaves your Mac if you click Copy Diagnostics in Settings › General.

</details>

<details>
<summary><strong>I already use Snipaste / PixPin / another screenshot tool. Will they conflict?</strong></summary>

They may want the same shortcuts. Settings › Shortcuts can scan for conflicts and let MSnip take priority, or you can switch to another preset or record your own.

</details>

<details>
<summary><strong>How is it only ~3 MB?</strong></summary>

Many screenshot tools ship an Electron or Qt runtime, a browser engine, ONNX or `ffmpeg`. MSnip uses only frameworks built into macOS (AppKit, ScreenCaptureKit, Vision, VideoToolbox, Accelerate, Translation), builds with `-Osize`, LLVM Outliner and stripped symbols, generates its ~40 KB palette-optimized icon in code, compresses its English localization table to ~39 KB with LZMA, and converts the Traditional Chinese interface at runtime from ~7 KB of LZMA-compressed phrase rules. Packaging and CI refuse any build over the size cap (see [How it compares](#how-it-compares) above).

</details>

<details>
<summary><strong>Why does Activity Monitor show more than 15 MB?</strong></summary>

MSnip starts at about 15 MB. The first time each kind of window appears, macOS builds font, icon, and color caches, so memory sits around 23 MB after a few captures and 51–62 MB after using each feature in our measurements. These caches are built only once: using the same features again adds nothing, and macOS reclaims some of them while idle (62 MB dropped to 57 MB after 10 idle minutes). If memory keeps climbing while you repeat the same feature, that is not expected, so please [open an issue](https://github.com/xy-tuoren/MSnip/issues). Full measurements are in the [memory report](docs/MEMORY.md).

</details>

<details>
<summary><strong>Can I use it commercially? Why not MIT?</strong></summary>

MSnip uses the PolyForm Noncommercial 1.0.0 license: the source is available, and personal, research and noncommercial use is free, but selling it, redistributing it under another name or bundling it into paid products is not allowed. For a commercial license, please [open an issue](https://github.com/xy-tuoren/MSnip/issues).

</details>

<details>
<summary><strong>Automation, architecture &amp; benchmarks (Raycast / URL Scheme / building)</strong></summary>

#### URL Scheme &amp; CLI triggers

Works with Raycast, Alfred, Shortcuts and shell scripts (externally triggered captures always open the interactive overlay for confirmation so other programs cannot silently borrow Screen Recording permission):

```bash
open "msnip://capture"     # also translate, ocr, silent-ocr, shelf, long, record, pin, settings
# Or trigger a running instance: MSnip --enter=ocr|shelf|long|video|pin
```

#### Architecture &amp; build commands

Zero third-party dependencies: algorithms and models live in `MSnipCore` (UI-free, unit-tested) and AppKit UI lives in `MSnip`. CI enforces `≤ 800` lines per file and runs 1,350+ unit test assertions.

```bash
swift build                          # compile check
swift run MSnipTests                 # run all unit tests
bash scripts/bundle.sh               # package for this Mac's architecture (arm64 ~3 MB unpacked)
bash scripts/bundle.sh --arch x86_64 # cross-compile the Intel build (~4–5 MB unpacked)
```

```text
Sources/
├── MSnipCore/      # geometry and snapping, annotation models, rendering, scroll stitching, GIF / MP4 encoding, OCR and translation config
├── MSnip/          # menu bar, capture overlay, pins, Shelf, collage, recording, OCR / translation windows and settings
└── MSnipTests/     # unit tests with no external framework
scripts/            # bundle.sh / generate-icon.swift / install.sh / notarize.sh / setup-cert.sh / update-cask.sh
```

#### Size and performance

| Item | Value | Notes |
| :--- | :--- | :--- |
| Apple silicon app (arm64) | ~3 MB (~2 MB zipped) | ~97% stripped Mach-O; enforced by packaging &amp; CI size check |
| Intel app (x86_64) | ~4–5 MB (~2–3 MB zipped) | enforced by packaging &amp; CI size check |
| Bundled resources | Icon ~40 KB · LZMA l10n ~45 KB | procedural palette-PNG icon set + LZMA-compressed localization |
| Launch RAM / CPU / deps | 15 MB / 0.0% / 0 external deps | event-driven zero polling |
| RAM after everyday captures | ~23 MB | no growth across repeated captures |
| RAM after using each feature | 51–62 MB | two measured runs; grows only on each feature's first use (system caches), flat on repeated use; `leaks` reports 0; windows dealloc on close; `--vision-worker` uses 50–140 MB while recognizing and exits after 25 s idle, freeing all of it. [Memory report](docs/MEMORY.md) |
| Capture overlay refresh | follows display | up to 120 Hz on ProMotion displays |

</details>

## Feedback, Acknowledgments &amp; License

- Found a bug or have an idea? Please [open an issue](https://github.com/xy-tuoren/MSnip/issues) (attaching Settings › General › Copy Diagnostics helps a lot). If MSnip helps you, a ⭐ star helps others find it.
- Thanks to the [LINUX DO](https://linux.do/) community for feedback, suggestions and support, and to the many great native macOS utilities that inspired this project.
- **License**: released under the [PolyForm Noncommercial License 1.0.0](LICENSE) (SPDX: `PolyForm-Noncommercial-1.0.0`, source-available, not an OSI open-source license) — **Allowed**: free personal, research and noncommercial use, building from source, and noncommercial sharing with original notices retained; **Not allowed**: commercial use, selling, rebranded redistribution or integration into paid products/services without written permission; **Commercial licensing**: contact via [GitHub Issues](https://github.com/xy-tuoren/MSnip/issues).

## Star History

<a href="https://www.star-history.com/#xy-tuoren/MSnip&Date">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=xy-tuoren/MSnip&type=Date&theme=dark" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=xy-tuoren/MSnip&type=Date" />
   <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=xy-tuoren/MSnip&type=Date" />
 </picture>
</a>

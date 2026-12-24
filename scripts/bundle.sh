#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"
source scripts/release-build.sh

APP_NAME="MSnip"
VERSION="1.5.4"
BUNDLE_ID="top.xy.msnip"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

HOST_ARCH="$(uname -m)"
TARGET_ARCH="$HOST_ARCH"
RELEASE=0
LOCAL_CERT=0
while [ $# -gt 0 ]; do
    case "$1" in
        --native)     TARGET_ARCH="$HOST_ARCH"; shift ;;
        --arch)
            [ $# -ge 2 ] || { echo "❌ --arch 需要 arm64 或 x86_64" >&2; exit 1; }
            TARGET_ARCH="$2"; shift 2 ;;
        --release)    RELEASE=1; shift ;;
        --local-cert) LOCAL_CERT=1; shift ;;
        *)
            echo "❌ 未知参数: $1（支持 --native / --arch arm64|x86_64 / --release / --local-cert）" >&2
            exit 1
            ;;
    esac
done
# 按芯片分别出包（不再打 Universal）：Apple 芯片包与 Intel 包各自独立，Homebrew 按架构自动选择
case "$TARGET_ARCH" in
    arm64)  SIZE_LIMIT_KB=3686 ;;   # 3.6 MB：放宽 arm64 体积守门红线，为原生性能优化与功能迭代留足余量
    x86_64) SIZE_LIMIT_KB=5120 ;;   # 5.0 MB：Intel 包同样的代码编出来比 arm64 大约三成，留足持续迭代余量
    *) echo "❌ 不支持的架构: ${TARGET_ARCH}（arm64 / x86_64）" >&2; exit 1 ;;
esac
MIN_MACOS="14.0"

# --release：用 Developer ID 证书签名并提交 Apple 公证（scripts/notarize.sh），证书或凭据缺失时在编译前就中断
if [ "$RELEASE" = "1" ]; then
    echo "==> 发版模式：检查 Developer ID 证书与公证凭据..."
    bash "$ROOT_DIR/scripts/notarize.sh" --check
fi

echo "==> [1/5] 运行单文件行数守门检查 (≤ 800 行)..."
OVER_LIMIT=0
while IFS= read -r file; do
    lines=$(wc -l < "$file" | tr -d ' ')
    if [ "$lines" -gt 800 ]; then
        echo "  ❌ 超出 800 行硬护栏: $file ($lines 行)"
        OVER_LIMIT=1
    fi
done < <(find Sources -name '*.swift')
if [ "$OVER_LIMIT" -ne 0 ]; then
    exit 1
fi
echo "  ✓ 所有 Swift 源文件均符合 ≤ 800 行护栏"

echo "==> [2/5] 构建 Release 二进制 (-Osize + 单单元 LLVM 优化 + 符号表裁剪)..."
# 用宿主机运行文案生成器，交叉打包 Intel 版也不依赖 Rosetta。生成的编号只在临时包内有效。
PACK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/msnip-package.XXXXXXXX")"
trap 'rm -rf "$PACK_DIR"' EXIT
build_localization_packer "$PACK_DIR"
"$PACK_DIR/pack-localizations" "$PACK_DIR"
prepare_release_package "$PACK_DIR" "$TARGET_ARCH-apple-macosx$MIN_MACOS"
check_release_reflection "$PACK_DIR" "$TARGET_ARCH-apple-macosx$MIN_MACOS"
echo "  ✓ 已核对 Release 反射依赖"

# 原文与公式预览模板压缩后直接放进只读段，省去 Base64 编码开销。主程序和宿主机验证包使用同一份数据。
L10N_LINK_FLAGS=(-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __msnip_l10n -Xlinker "$PACK_DIR/Source.lzma")
LATEX_LINK_FLAGS=(-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __msnip_latex -Xlinker "$PACK_DIR/Latex.lzma")
# 通过单 LLVM 单元合并、跨模块优化和仅导出 _main 缩小体积。
release_flags "$TARGET_ARCH"
BUILD_FLAGS=(
    "${L10N_LINK_FLAGS[@]}"
    "${LATEX_LINK_FLAGS[@]}"
    --package-path "$PACK_DIR"
    -c release --product "$APP_NAME"
    -Xswiftc -I -Xswiftc "$PACK_DIR/Imports"
    -Xswiftc -DMSNIP_INDEXED_LOCALIZATION
    -Xswiftc -DMSNIP_COMPRESSED_LATEX_HTML
    "${RELEASE_LINK_FLAGS[@]}"
)
for flag in "${RELEASE_SWIFT_FLAGS[@]}"; do BUILD_FLAGS+=(-Xswiftc "$flag"); done
SDK_VER="$(xcrun --show-sdk-version 2>/dev/null || echo 15.0)"

if [ "$TARGET_ARCH" != "$HOST_ARCH" ]; then
    BUILD_FLAGS+=(--triple "${TARGET_ARCH}-apple-macosx${MIN_MACOS}")
fi
swift build "${BUILD_FLAGS[@]}"
BUILT_SRC="$(swift build "${BUILD_FLAGS[@]}" --show-bin-path)/$APP_NAME"
rm -rf "$DIST_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"
FINAL_BIN="$DIST_DIR/${APP_NAME}_bin"
cp "$BUILT_SRC" "$FINAL_BIN"
/usr/bin/vtool -set-build-version macos "$MIN_MACOS" "$SDK_VER" -replace -output "$FINAL_BIN" "$FINAL_BIN" 2>/dev/null || true
BUILT_ARCHS="$(lipo -archs "$FINAL_BIN")"
if [ "$BUILT_ARCHS" != "$TARGET_ARCH" ]; then
    echo "  ❌ 架构校验失败：期望 ${TARGET_ARCH}，实际 $BUILT_ARCHS" >&2
    exit 1
fi
echo "  ✓ 已生成 ${TARGET_ARCH} 二进制（最低 macOS ${MIN_MACOS}，SDK ${SDK_VER}）"

strip "$FINAL_BIN" 2>/dev/null || strip -x "$FINAL_BIN" 2>/dev/null || true
cp "$FINAL_BIN" "$MACOS_DIR/$APP_NAME"
rm -f "$FINAL_BIN"
chmod +x "$MACOS_DIR/$APP_NAME"

# 交叉构建时不能直接运行成品，核对链接、vtool 和 strip 后的实际段内容。
SOURCE_SECTION="$(otool -l "$MACOS_DIR/$APP_NAME" | awk '
    $1 == "sectname" && ($2 == "__swift5_fieldmd" || $2 == "__swift5_reflstr") {
        print "  ❌ 发布程序意外包含反射段 " $2 > "/dev/stderr"
        exit 1
    }
    $1 == "sectname" { found = ($2 == "__msnip_l10n") }
    found && $1 == "segname" { found = ($2 == "__TEXT") }
    found && $1 == "size" { bytes = $2 }
    found && $1 == "offset" { print bytes, $2; found = 0 }
')"
if [[ ! "$SOURCE_SECTION" =~ ^(0x[0-9a-fA-F]+)[[:space:]]+([0-9]+)$ ]] ||
   ! dd if="$MACOS_DIR/$APP_NAME" bs=1 skip="${BASH_REMATCH[2]}" count="$((BASH_REMATCH[1]))" 2>/dev/null | cmp -s - "$PACK_DIR/Source.lzma"; then
    echo "  ❌ 主程序未完整嵌入简中文案" >&2
    exit 1
fi
LATEX_SECTION="$(otool -l "$MACOS_DIR/$APP_NAME" | awk '
    $1 == "sectname" { found = ($2 == "__msnip_latex") }
    found && $1 == "segname" { found = ($2 == "__TEXT") }
    found && $1 == "size" { bytes = $2 }
    found && $1 == "offset" { print bytes, $2; found = 0 }
')"
if [[ ! "$LATEX_SECTION" =~ ^(0x[0-9a-fA-F]+)[[:space:]]+([0-9]+)$ ]] ||
   ! dd if="$MACOS_DIR/$APP_NAME" bs=1 skip="${BASH_REMATCH[2]}" count="$((BASH_REMATCH[1]))" 2>/dev/null | cmp -s - "$PACK_DIR/Latex.lzma"; then
    echo "  ❌ 主程序未完整嵌入 LaTeX 预览模板" >&2
    exit 1
fi
# 防止 LTO/死代码裁剪误删 Objective-C 类注册表，导致运行时 NSWindow/NSView KVO 触发 _objc_fatal
# 读完 otool 的输出，避免 grep -q 提前关闭管道，让 pipefail 把 SIGPIPE 误报为缺段。
if ! otool -l "$MACOS_DIR/$APP_NAME" | awk '$1 == "sectname" && $2 == "__objc_classlist" { found = 1 } END { exit !found }'; then
    echo "  ❌ 主程序缺失 __objc_classlist 段（ObjC 类未被注册，运行时将崩溃）" >&2
    exit 1
fi

echo "==> [3/5] 生成纯矢量调色板 PNG 应用图标 AppIcon.icns 并编译本地化文案..."
swift "$ROOT_DIR/scripts/generate-icon.swift" "$RES_DIR/AppIcon.icns"
# Resources/<语言>.lproj/*.strings 以 UTF-8 文本打包并去掉整行注释与空行：
# 二进制 plist 会把含「·」「…」等非 ASCII 字符的英文整串存成 UTF-16，反而比 UTF-8 文本大约 20%。
# 打包后再校验语法与条目数，与源文件不一致直接中断。
# 英文只装入与主程序配套的有序译文，繁体保留词组和整条译文，InfoPlist.strings 由系统读取。
for LPROJ in "$ROOT_DIR"/Resources/*.lproj; do
    LPROJ_DEST="$RES_DIR/$(basename "$LPROJ")"
    mkdir -p "$LPROJ_DEST"
    for STRINGS in "$LPROJ"/*.strings; do
        OUT="$LPROJ_DEST/$(basename "$STRINGS")"
        if [ "$STRINGS" = "$ROOT_DIR/Resources/en.lproj/Localizable.strings" ]; then
            cp "$PACK_DIR/Localizable.values.lzma" "$LPROJ_DEST/"
            continue
        fi
        sed -e '/^\/\*.*\*\/$/d' -e '/^[[:space:]]*$/d' "$STRINGS" > "$OUT"
        SRC_N="$(plutil -p "$STRINGS" 2>/dev/null | grep -c ' => ' || true)"
        OUT_N="$(plutil -p "$OUT" 2>/dev/null | grep -c ' => ' || true)"
        if ! plutil -lint -s "$OUT" || [ "$SRC_N" = "0" ] || [ "$SRC_N" != "$OUT_N" ]; then
            echo "  ❌ 本地化文件语法错误或条目丢失: $STRINGS ($SRC_N → $OUT_N)" >&2
            exit 1
        fi
        if [ "$(basename "$STRINGS")" = "Localizable.strings" ]; then
            compression_tool -encode -a lzma -i "$OUT" -o "$OUT.lzma"
            compression_tool -decode -a lzma -i "$OUT.lzma" -o "$OUT.check"
            if ! cmp -s "$OUT" "$OUT.check"; then
                echo "  ❌ 译文表 LZMA 压缩后无法还原: $STRINGS" >&2
                exit 1
            fi
            rm -f "$OUT" "$OUT.check"
        fi
    done
done
echo "  ✓ 已编译本地化资源: $(cd "$RES_DIR" && ls -d *.lproj | tr '\n' ' ')"

echo "==> [4/5] 写入 Info.plist 并签名..."
cat > "$CONTENTS/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
        <string>zh-Hant</string>
    </array>
    <key>CFBundleAlternateNames</key>
    <array>
        <string>麦截</string>
        <string>麥截</string>
    </array>
    <key>MDItemKeywords</key>
    <string>Mac 截图工具, 截图, 截屏, 长截图, 滚动截图, 贴图, 录屏, 识字, 截图翻译, 截圖工具, 截圖, 截取螢幕, 長截圖, 捲動截圖, 貼圖, 螢幕錄影, 文字辨識, 截圖翻譯, screenshot, screen capture, scrolling screenshot, screen recording, OCR, translation</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>$MIN_MACOS</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>CFBundleURLName</key>
            <string>$BUNDLE_ID</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>msnip</string>
            </array>
        </dict>
    </array>
    <key>NSScreenCaptureUsageDescription</key>
    <string>MSnip 需要屏幕录制权限以捕捉并冻结当前屏幕区域供你圈记和贴图。</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>MSnip 仅在你主动开启「麦克风旁白」录屏时使用麦克风录制人声。</string>
</dict>
</plist>
EOF

# 在临时验证包中运行宿主机版本，不启动主应用，也不需要运行交叉编译出的可执行文件。
CHECK_CONTENTS="$PACK_DIR/Check.app/Contents"
mkdir -p "$CHECK_CONTENTS/MacOS"
cp "$CONTENTS/Info.plist" "$CHECK_CONTENTS/"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID.localization-check" "$CHECK_CONTENTS/Info.plist"
cp -R "$RES_DIR" "$CHECK_CONTENTS/Resources"
swiftc -Osize -package-name MSnip -parse-as-library -DMSNIP_INDEXED_LOCALIZATION \
    scripts/verify-localizations.swift "$PACK_DIR"/Sources/MSnipCore/{Localization,CompactSort,IndexedStrings,BundledLocalization}.swift \
    "${L10N_LINK_FLAGS[@]}" -o "$CHECK_CONTENTS/MacOS/$APP_NAME"
for LANGUAGE in zh-Hans zh-Hant en; do
    "$CHECK_CONTENTS/MacOS/$APP_NAME" "$LANGUAGE" -AppleLanguages "(\"$LANGUAGE\")"
done

ENTITLEMENTS="$ROOT_DIR/Resources/MSnip.entitlements"
if [ ! -f "$ENTITLEMENTS" ]; then
    echo "  ❌ 缺少签名权限声明文件: $ENTITLEMENTS" >&2
    exit 1
fi

if [ "$RELEASE" = "1" ]; then
    bash "$ROOT_DIR/scripts/notarize.sh" "$APP_BUNDLE"
elif [ "$LOCAL_CERT" = "1" ]; then
    SIGN_ID="${MSNIP_SIGN_IDENTITY:-}"
    if [ -z "$SIGN_ID" ]; then
        DETECTED_CERT="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/MSnip Local Signer|Apple Development/ && !s {print $2; s=1}')"
        SIGN_ID="${DETECTED_CERT:--}"
    fi
    if [ "$SIGN_ID" != "-" ]; then
        echo "  ✓ 使用本机开发固定证书签名 ($SIGN_ID) — 仅限本机自用，升级免重授权限"
        LOCAL_SIGN=(codesign --force --options runtime --entitlements "$ENTITLEMENTS" --identifier "$BUNDLE_ID" --sign "$SIGN_ID")
        # setup-cert.sh 生成的单张自签名证书实测 CMS 约 1.8 KB，避免默认预留额外占用一个 16 KB 页。
        # 其他证书链或不支持该参数的工具链仍按系统默认大小签名。
        if [ "$SIGN_ID" != "MSnip Local Signer" ] || ! "${LOCAL_SIGN[@]}" --signature-size=2048 "$APP_BUNDLE"; then
            "${LOCAL_SIGN[@]}" "$APP_BUNDLE"
        fi
        codesign --verify --strict "$APP_BUNDLE"
    else
        echo "  ✓ 未找到本机开发证书，回退 ad-hoc 签名"
        codesign --force --options runtime --entitlements "$ENTITLEMENTS" --identifier "$BUNDLE_ID" --sign - "$APP_BUNDLE"
    fi
else
    # 公开发布（非 --release 公证）默认强制使用 ad-hoc 签名：严禁把仅本机信任的自签名证书 MSnip Local Signer 签进分发包，
    # 否则其他 Mac 的 macOS TCC 校验不受信任根证书会永远失败，导致用户陷入「反复提示授权」死循环。
    echo "  ✓ 使用通用 ad-hoc 签名（可跨机器正常授权；本机开发免重授权限请走 scripts/install.sh --rebuild）"
    codesign --force --options runtime --entitlements "$ENTITLEMENTS" --identifier "$BUNDLE_ID" --sign - "$APP_BUNDLE"
    if codesign -dvvv "$APP_BUNDLE" 2>&1 | grep -q "Authority=MSnip Local Signer"; then
        echo "  ❌ 守门拦截：公开发布包误含本机自签名证书 MSnip Local Signer" >&2
        exit 1
    fi
fi

if ! codesign -d --entitlements - --xml "$APP_BUNDLE" 2>/dev/null | grep -q "com.apple.security.device.audio-input"; then
    echo "  ❌ 守门拦截：加固运行时缺少 com.apple.security.device.audio-input 权限声明，会导致无法申请麦克风权限" >&2
    exit 1
fi

echo "==> [5/5] 校验体积红线并生成分发产物..."
APP_KB="$(du -sk "$APP_BUNDLE" | awk '{print $1}')"
if [ "$APP_KB" -gt "$SIZE_LIMIT_KB" ]; then
    echo "  ❌ App 体积超标: ${APP_KB} KB > ${SIZE_LIMIT_KB} KB" >&2
    du -sk "$CONTENTS"/* "$RES_DIR"/* 2>/dev/null | sort -n >&2 || true
    size -l -m "$MACOS_DIR/$APP_NAME" 2>/dev/null | grep -E "^Segment |total" >&2 || true
    exit 1
fi

ZIP_PATH=""
if [ "$LOCAL_CERT" = "0" ]; then
    ZIP_PATH="$DIST_DIR/${APP_NAME}-v${VERSION}-macOS-${TARGET_ARCH}.zip"
    ditto -c -k --zlibCompressionLevel 9 --keepParent "$APP_BUNDLE" "$ZIP_PATH"
fi

echo ""
echo "=========================================="
echo "✅ 打包完成！"
echo "  App 路径: $APP_BUNDLE"
echo "  二进制架构: $(file "$MACOS_DIR/$APP_NAME" | sed 's/.*: //')"
echo "  图标大小: $(du -sh "$RES_DIR/AppIcon.icns" | awk '{print $1}')"
echo "  App 总大小: $(du -sh "$APP_BUNDLE" | awk '{print $1}') (${APP_KB} KB ≤ ${SIZE_LIMIT_KB} KB)"
if [ -n "$ZIP_PATH" ]; then
    echo "  Zip 包大小: $(du -sh "$ZIP_PATH" | awk '{print $1}') ($(basename "$ZIP_PATH"))"
    echo "  Zip SHA256: $(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
else
    echo "  本机自用模式（--local-cert）：已跳过生成公开分发 Zip，防止本机自签名证书外泄"
fi
echo "=========================================="
if [ "$RELEASE" = "1" ]; then
    echo "  已用 Developer ID 签名并完成 Apple 公证与盖章"
fi

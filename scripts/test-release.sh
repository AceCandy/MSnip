#!/usr/bin/env bash
# 在临时目录执行与包内主程序同一组优化的回归，不会写入 dist 或用户配置。
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release-build.sh

work="$(mktemp -d "${TMPDIR:-/tmp}/msnip-release-test.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
arch="$(uname -m)"
triple="$arch-apple-macosx14.0"
release_flags "$arch"
prepare_release_imports "$work" "$triple"
compile=(swiftc -swift-version 5 -package-name MSnip -module-name MSnip -DSWIFT_PACKAGE
    -target "$triple" -I "$work/Imports" -whole-module-optimization
    "${RELEASE_SWIFT_FLAGS[@]}" "${RELEASE_LINK_FLAGS[@]}")

if [[ "$#" -eq 0 ]]; then
    bash scripts/test-release-packaging.sh
    echo '==> Release 单模块单测'
    sources=()
    while IFS= read -r -d '' file; do sources+=("$file"); done < <(
        find "$PWD/Sources/MSnipCore" "$PWD/Sources/MSnipTests" -name '*.swift' -print0
    )
    "${compile[@]}" "${sources[@]}" -o "$work/MSnipTests"
    "$work/MSnipTests"
elif [[ "$#" != 1 || ( "$1" != "--translation" && "$1" != "--overlay-copy" && "$1" != "--recording" && "$1" != "--vision" ) ]]; then
    echo "用法: bash scripts/test-release.sh [--translation | --overlay-copy | --recording | --vision]" >&2
    exit 2
fi

echo '==> Release 应用回归'
bridge="$PWD/Sources/MSnip/Translation/AppleNativeTranslator.swift"
sources=()
while IFS= read -r -d '' file; do
    if [[ "$file" != "$PWD/Sources/MSnip/main.swift" && "$file" != "$bridge" ]]; then sources+=("$file"); fi
done < <(find "$PWD/Sources/MSnipCore" "$PWD/Sources/MSnip" -name '*.swift' -print0)
# 附加测试入口只用于访问同一文件的 private 视图，避免为测试调整业务代码的访问级别。
{ cat "$bridge"; echo; cat scripts/ReleaseTranslationTests.swift; } > "$work/AppleNativeTranslator.swift"
"${compile[@]}" -parse-as-library "${sources[@]}" "$work/AppleNativeTranslator.swift" \
    scripts/ReleaseOverlayCopyTests.swift scripts/ReleaseRecordingTests.swift scripts/ReleaseVisionTests.swift -o "$work/AppTests"
"$work/AppTests" "$@"

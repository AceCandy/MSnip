#!/usr/bin/env bash
# 直接跑与 bundle.sh 相同的临时包和反射检查。所有负例都必须因预期原因失败。
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release-build.sh
work="$(mktemp -d "${TMPDIR:-/tmp}/msnip-guard.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
triple="$(uname -m)-apple-macosx14.0"
fixture="$work/fixture"
app="$fixture/Sources/MSnip"
core="$fixture/Sources/MSnipCore"
mkdir -p "$app" "$core/Foo" "$fixture/Sources/MSnipTests" "$fixture/Resources/en.lproj"
echo '"测试" = "Test";' > "$fixture/Resources/en.lproj/Localizable.strings"
echo 'func L(_ id: Int) -> Int { id }
let sample = L("测试")' > "$core/Sample.swift"

# 两条路径在旧版压平后都是 Core__Foo__Bar.swift。保留注释、字符串里的同名导入与反射示例。
echo 'enum First { static let value = 1 }' > "$core/Foo/Bar.swift"
echo 'enum Second { static let value = 2 }' > "$core/Foo__Bar.swift"
cat > "$app/main.swift" <<'SWIFT'
import MSnipCore  // trailing comment
/* @State Swift.dump(42) /* Mirror(reflecting: 42) */ */
#if DEBUG
_ = Swift.Mirror(reflecting: 0)
#endif
let text = #"""
import MSnipCore
@Environment String(reflecting: 42)
"""#
print(First.value + Second.value, text)
SWIFT
build_localization_packer "$work"
(cd "$fixture" && "$work/pack-localizations" "$work")
grep -Fq 'let sample = L(0)' "$work/Sources/MSnipCore/Sample.swift"
grep -Fq 'let sample = L("测试")' "$core/Sample.swift"
prepare_release_package "$work" "$triple"
check_release_reflection "$work" "$triple"
cmp "$app/main.swift" "$work/Sources/MSnip/main.swift"
build=(swift build -c release --package-path "$work" --product MSnip -Xswiftc -I -Xswiftc "$work/Imports")
"${build[@]}"
bin="$("${build[@]}" --show-bin-path)/MSnip"
[[ "$("$bin")" == $'3 import MSnipCore\n@Environment String(reflecting: 42)' ]] || exit 1

# 生成文件若已被占用，原文件和临时副本都必须保留。
echo 'struct Existing {}' > "$core/BundledLocalization.swift"
mkdir "$work/conflict"
if (cd "$fixture" && "$work/pack-localizations" "$work/conflict") >"$work/conflict.log" 2>&1; then
    echo '❌ 不应覆盖现有 BundledLocalization.swift' >&2
    exit 1
fi
cmp "$core/BundledLocalization.swift" "$work/conflict/Sources/MSnipCore/BundledLocalization.swift"

cat > "$work/Sources/MSnip/Unsafe.swift" <<'SWIFT'
import SwiftUI
typealias Reflection = Swift.Mirror
typealias Alias<T> = SwiftUI.State<T>
typealias Text = String
final class Model: ObservableObject {}
struct Example: View {
    @Alias var number = 1
    @SwiftUI.Binding var flag: Bool
    @ObservedObject var model = Model()
    @Namespace var space
    @Environment(\.scenePhase) var phase
    var body: some View { Color.clear }
}
@propertyWrapper struct Custom: DynamicProperty { var wrappedValue = 0 }
#if MSNIP_INDEXED_LOCALIZATION
func bad(_ x: Int) {
    let inspect = Reflection.init(reflecting:)
    _ = inspect(x)
    _ = #"\#(Swift.Mirror.init(reflecting: x))"#
    _ = Text.init(
        reflecting: x)
    Swift.dump(x)
    Swift.debugPrint(x)
}
#endif
SWIFT
if check_release_reflection "$work" "$triple" >"$work/log" 2>&1; then
    echo '❌ 未拦截反射回归样例' >&2
    exit 1
fi
for pattern in 'Mirror' 'String(reflecting:)' dump State Binding Environment ObservedObject Namespace DynamicProperty debugPrint; do
    grep -Fq "不允许 $pattern" "$work/log" || { cat "$work/log" >&2; exit 1; }
done
echo '  ✓ 保留目录和导入，拦截反射及动态属性'

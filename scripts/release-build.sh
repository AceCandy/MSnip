#!/usr/bin/env bash
# bundle.sh 和独立回归共用，只操作本次创建的临时目录。

# 部分 CLT 6.4 的 swift-driver 在非 ASCII 的 TMPDIR 下连 --version 都会崩溃。
# 仅让当前构建进程使用 macOS 的用户临时目录，项目路径仍可包含中文。
if printf '%s' "${TMPDIR:-}" | LC_ALL=C grep -q '[^[:print:]]'; then
    TMPDIR="$(getconf DARWIN_USER_TEMP_DIR)"
    export TMPDIR
fi

build_localization_packer() {
    swiftc -O -package-name MSnip -parse-as-library \
        scripts/pack-localizations.swift Sources/MSnipTests/LocalizationScanner.swift \
        Sources/MSnipCore/{Localization,CompactSort,IndexedStrings}.swift -o "$1/pack-localizations"
}

# 空模块只交给编译器解析 import。真正的 Core 定义仍与 App 一次编译，不生成或链接空库。
prepare_release_imports() {
    local dir="$1" triple="$2"
    mkdir "$dir/Imports"
    printf '\n' | swiftc -parse-as-library -module-name MSnipCore -target "$triple" \
        -emit-module -emit-module-path "$dir/Imports/MSnipCore.swiftmodule" -
}

prepare_release_package() {
    local dir="$1" triple="$2"
    prepare_release_imports "$dir" "$triple"
    # 复用原清单及两组框架设置。保留源码相对路径，Swift 编译器会明确报告同名文件。
    cat Package.swift - > "$dir/Package.swift" <<'SWIFT'

let app = package.targets.first { $0.name == "MSnip" }!
let core = package.targets.first { $0.name == "MSnipCore" }!
app.path = "Sources"
app.sources = ["MSnip", "MSnipCore"]
app.exclude = ["MSnipTests"]
app.dependencies = []
app.linkerSettings = (app.linkerSettings ?? []) + (core.linkerSettings ?? [])
package.products.removeAll { $0.name != "MSnip" }
package.targets = [app]
SWIFT
}

# 检查当前架构、Release 条件编译后的未优化 SIL。编译器已解析限定名、别名、插值及包装器。
# 只看函数引用和协议遵循，不读注释、字符串或同名的业务方法。输出格式的正反例见 test-release-packaging.sh。
check_release_reflection() {
    local dir="$1" triple="$2" file
    local sources=()
    while IFS= read -r -d '' file; do
        sources+=("$file")
    done < <(find "$dir/Sources/MSnip" "$dir/Sources/MSnipCore" -name '*.swift' -print0)
    swiftc -swift-version 5 -package-name MSnip -module-name MSnip -target "$triple" \
        -I "$dir/Imports" -DSWIFT_PACKAGE -DMSNIP_INDEXED_LOCALIZATION \
        -whole-module-optimization -emit-silgen -Xllvm -sil-print-debuginfo \
        "${sources[@]}" -o - | LC_ALL=C awk '
        function location(line) {
            if (match(line, /loc "[^"]+":[0-9]+:[0-9]+/)) {
                line = substr(line, RSTART+4, RLENGTH-4)
                sub(/^".*\/Sources\//, "Sources/", line)
                sub(/":/, ":", line)
                return line
            }
            return ""
        }
        function reject(api, where) {
            if (!reported[api,where]++) print "  ❌ " where " 不允许 " api "（Release 关闭了反射元数据）"
            failed = 1
        }
        /^sil_stage raw/ { raw = 1 }
        /^sil_scope [0-9]+ \{ loc / { scope[$2] = location($0) }
        /^sil_witness_table .*: DynamicProperty module / { reject("DynamicProperty", $0) }
        /^  %[0-9]+ = function_ref @\$s/ {
            symbol = $4
            if (symbol ~ /^@\$ss6MirrorV/) api = "Mirror"
            else if (symbol ~ /^@\$sSS10reflecting/) api = "String(reflecting:)"
            else if (symbol ~ /^@\$ss4dump_/) api = "dump"
            else if (symbol ~ /^@\$ss10debugPrint_/) api = "debugPrint"
            else if (symbol ~ /^@\$s(7SwiftUI|11SwiftUICore|9SwiftData)[0-9]+[[:alpha:]]+[VC](12wrapped|14projected)Value/) {
                api = symbol
                sub(/^@\$s(7SwiftUI|11SwiftUICore|9SwiftData)[0-9]+/, "", api)
                sub(/[VC](12wrapped|14projected)Value.*/, "", api)
            } else next
            where = location($0)
            if (!where && match($0, /scope [0-9]+/)) where = scope[substr($0, RSTART+6, RLENGTH-6)]
            reject(api, where ? where : symbol)
        }
        END {
            if (!raw) print "  ❌ 未获得 Swift SIL，无法检查反射依赖"
            if (!raw || failed) exit 1
        }' >&2
}

# 由 swift build 逐项转发给 swiftc，回归程序直接使用同一组优化与链接选项。
release_flags() {
    local arch="$1" help
    RELEASE_SWIFT_FLAGS=(
        -Osize
        -gnone
        # 省略字段和闭包捕获反射表。改动时同步更新反射检查及 Release 回归。
        -Xfrontend -disable-reflection-metadata
        -cross-module-optimization
        -Xfrontend -enable-single-module-llvm-emission
        # 把重复的 LLVM 指令序列与等价函数合并，并在两端统一启用 IR 层分支合并与保守内联。
        -Xllvm -ir-outliner
        -Xllvm -enable-linkonceodr-ir-outlining
        -Xllvm -enable-linkonceodr-outlining
        -Xllvm -enable-merge-functions
        -Xllvm -mergefunc-use-aliases
        -Xllvm -swiftmergefunc-threshold=3
        -Xllvm -enable-gvn-hoist
        -Xllvm -enable-gvn-sink
        -Xllvm -tail-merge-size=1
        -Xllvm -inline-threshold=0
        # 只在打包时禁用 LLVM 增量代码生成，避免沿用启用上述选项之前的目标文件。
        -Xfrontend -disable-incremental-llvm-codegen
        -Xfrontend -internalize-at-link
    )
    RELEASE_LINK_FLAGS=(
        -Xlinker -dead_strip
        -Xlinker -dead_strip_dylibs
        -Xlinker -x
        -Xlinker -exported_symbol -Xlinker _main
        # 不写函数起始表（LC_FUNCTION_STARTS，只供调试器与性能分析器在无符号时划分函数，运行时不读；
        # 崩溃符号化用 dSYM 不受影响），arm64 约省 33 KB
        -Xlinker -no_function_starts
        # ObjC 消息桩用精简版（每个 12 字节，默认快速版 32 字节；多一次取址，可忽略），arm64 约省 16 KB
        -Xlinker -objc_stubs_small
    )
    # macOS 15 运行机的 Swift 6.2 不识别这个 LLVM 选项。用空输入探测，兼容不同 Xcode 工具链。
    if swiftc -parse -Xllvm -enable-global-merge-func - </dev/null >/dev/null 2>&1; then
        RELEASE_SWIFT_FLAGS+=(-Xllvm -enable-global-merge-func)
    fi
    if [ "$arch" = "x86_64" ]; then
        # x86_64 默认不开启 Machine Outliner，直接开启会因大量小函数回退到 DWARF .eh_frame 抵消收益；
        # 设 20 字节门槛并配合叶子候选与二次扫描，仅在无法生成 Compact Unwind 时才写 .eh_frame。
        RELEASE_SWIFT_FLAGS+=(
            -Xllvm -enable-global-merge
            -Xllvm -enable-misched=false
            -Xllvm -machine-outliner-reruns=2
            -Xllvm -enable-machine-outliner=always
            -Xllvm -outliner-leaf-descendants
            -Xllvm -outliner-benefit-threshold=20
            -Xllvm -x86-and-imm-shrink
            -Xllvm -emit-dwarf-unwind=no-compact-unwind
        )
    else
        # arm64 共用函数序言、尾声及 ObjC 类消息桩，合并相同的机器码。保留运行时检查。
        RELEASE_SWIFT_FLAGS+=(
            -Xllvm -homogeneous-prolog-epilog
            -Xllvm -enable-misched=false
            -Xllvm -machine-outliner-reruns=2
        )
    fi
    # 按当前工具链支持情况按需启用较新的 Swift 前端优化选项（兼容 Swift 6.2 CI 与 Swift 6.3 本机工具链）。
    help="$(swiftc -frontend -help-hidden 2>/dev/null || true)"
    # Intel 默认在每个调用点加载选择子。让相同方法共用链接器的消息桩，保留结构体返回的独立调用约定。
    if [ "$arch" = "x86_64" ] && [[ "$help" == *"-enable-objc-msgsend-selector-stubs"* ]]; then
        RELEASE_SWIFT_FLAGS+=(-Xfrontend -enable-objc-msgsend-selector-stubs)
    fi
    if [ "$arch" != "x86_64" ] && [[ "$help" == *"-enable-objc-msgsend-class-selector-stubs"* ]]; then
        RELEASE_SWIFT_FLAGS+=(-Xfrontend -enable-objc-msgsend-class-selector-stubs)
    fi
    # 允许链接器 -dead_strip 一并剔除已死代码类型的协议一致性记录（纯链接期裁剪，不改变运行时 ABI）。
    if [[ "$help" == *"-conditional-runtime-records"* ]]; then
        RELEASE_SWIFT_FLAGS+=(-Xfrontend -conditional-runtime-records)
    fi
    # 省略静态预特化泛型元数据表，改为首次使用时由 macOS 14+ Swift 运行时按需实例化，零行为变化。
    if [[ "$help" == *"-disable-generic-metadata-prespecialization"* ]]; then
        RELEASE_SWIFT_FLAGS+=(-Xfrontend -disable-generic-metadata-prespecialization)
    fi
    # 合并相同的运行时检查失败指令，保留越界、溢出等检查。
    if [[ "$help" == *"-mergeable-traps"* ]]; then
        RELEASE_SWIFT_FLAGS+=(-Xfrontend -mergeable-traps)
    fi
    # 在 -Osize 下减少大型调用方的函数内联，避免把同一段机器码复制到多处。
    if [[ "$help" == *"-sil-inline-caller-benefit-reduction-factor"* ]]; then
        RELEASE_SWIFT_FLAGS+=(-Xfrontend -sil-inline-caller-benefit-reduction-factor -Xfrontend 5)
    fi
}

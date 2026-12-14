// 离线运行，PNG 与 meta.json 均从素材目录读取。
import Foundation

let usage = "Replay <素材目录> [--filter 子串] [--mode full,short,short-top,short-bottom] [--traj gentle,fast,updown,auto,tail] [--compare | --save-golden] [--dump 名称/轨迹/模式] [--dump-to PNG] [--report 新建的JSON文件] [--expect-cases 数量] | --self-test | --desktop-1x <实机用例> <导出PNG>"

struct Options {
    var root = URL(fileURLWithPath: ".")
    var filter: String?, dump: String?, reportURL: URL?, dumpTo: URL?, expect: Int?
    var modes = ["full", "short"]
    /// 默认只跑三种手动滚法，素材库固定 126 例；auto 是模仿自动滚动的轨迹，tail 是自动滚到真正的页底，另行指定
    var trajectories = ["gentle", "fast", "updown"]
    var compare = false, saveGolden = false
    var dumpURL: URL { dumpTo ?? root.appendingPathComponent("dump.png") }
    func golden(_ test: ReplayCase) -> URL { root.appendingPathComponent("golden/\(test.key).png") }

    init(_ arguments: [String]) throws {
        var args = arguments[...]
        if let path = args.first, !path.hasPrefix("--") { root = URL(fileURLWithPath: path); args = args.dropFirst() }
        while let flag = args.popFirst() {
            func value() throws -> String {
                guard let v = args.popFirst(), !v.hasPrefix("--") else { throw ReplayError("\(flag) 缺少参数") }
                return v
            }
            switch flag {
            case "--filter": filter = try value()
            case "--mode": modes = try value().components(separatedBy: ",")
            case "--traj": trajectories = try value().components(separatedBy: ",")
            case "--compare": compare = true
            case "--save-golden": saveGolden = true
            case "--dump": dump = try value()
            case "--dump-to": dumpTo = URL(fileURLWithPath: try value())
            case "--report": reportURL = URL(fileURLWithPath: try value())
            case "--expect-cases":
                let n = try value()
                guard let count = Int(n), count > 0 else { throw ReplayError("用例数无效 \(n)") }; expect = count
            default: throw ReplayError("未知参数 \(flag)\n\(usage)")
            }
        }
        guard modes.allSatisfy({ ["full", "short", "short-top", "short-bottom"].contains($0) }), Set(modes).count == modes.count,
              trajectories.allSatisfy({ ["gentle", "fast", "updown", "auto", "tail"].contains($0) }), Set(trajectories).count == trajectories.count,
              !(compare && saveGolden), dump != nil || dumpTo == nil else { throw ReplayError(usage) }
    }

    func cases() throws -> [ReplayCase] {
        let fm = FileManager.default
        let dirs = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        var names = Set<String>()
        for dir in dirs where !["golden", "harness"].contains(dir.lastPathComponent) {
            if trajectories.contains(where: { fm.fileExists(atPath: dir.appendingPathComponent($0).path) }) { names.insert(dir.lastPathComponent) }
        }
        let goldenRoot = root.appendingPathComponent("golden")
        if compare && fm.fileExists(atPath: goldenRoot.path) {
            for url in try fm.contentsOfDirectory(at: goldenRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
                where try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true { names.insert(url.lastPathComponent) }
        }
        var cases = [ReplayCase]()
        for name in names.sorted() {
            for trajectory in trajectories {
                for mode in modes {
                    let test = ReplayCase(name: name, trajectory: trajectory, mode: mode)
                    if let filter, !test.key.contains(filter) { continue }
                    if saveGolden && fm.fileExists(atPath: golden(test).path) { throw ReplayError("已有 golden，拒绝改写 \(test.key)") }
                    cases.append(test)
                }
            }
        }
        guard !cases.isEmpty else { throw ReplayError("没有匹配用例") }
        if let expect, expect != cases.count { throw ReplayError("发现 \(cases.count) 例，应为 \(expect)") }
        if let dump, !cases.contains(where: { $0.key == dump }) { throw ReplayError("没有匹配的 dump 用例 \(dump)") }
        return cases
    }
}

func run(_ options: Options) throws -> Int32 {
    let cases = try options.cases()
    var reports = [CaseReport]()
    for test in cases {
        let report: CaseReport
        do { report = try autoreleasepool { try replay(test, options: options) } }
        catch { report = CaseReport(key: test.key, reasons: [String(describing: error)]) }
        print(report.line); fflush(stdout); reports.append(report)
    }
    if let url = options.reportURL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try saveNew(encoder.encode(reports), at: url)
    }
    let ok = reports.filter { $0.verdict == "✅" }.count, partial = reports.filter { $0.verdict == "🟡" }.count
    let failed = cases.count - ok - partial
    print("合计 \(cases.count) 例，✅ \(ok)，🟡 \(partial)，❌ \(failed)")
    let flagged = reports.compactMap(\.pixels).filter { $0.narrow + $0.mosaic > 0 }
    let allowed = reports.filter { $0.verdict != "❌" && $0.pixels?.strictRowCheck == "unverified-composite" }.count
    print("严格列有待核合成 \(flagged.count) 例，其中主判定通过或诚实缺失 \(allowed) 例；少数分区未匹配 \(flagged.reduce(0) { $0 + $1.narrow }) 行，跨帧拼行 \(flagged.reduce(0) { $0 + $1.mosaic }) 行")
    let copied = reports.compactMap(\.fixedCopies).filter { $0.rows > 0 }
    print("固定元素重复 \(copied.count) 例 \(copied.reduce(0) { $0 + $1.rows }) 行")
    if options.compare {
        let same = reports.filter { $0.golden?.status == "identical" }.count
        let changed = reports.filter { ["pixels", "size"].contains($0.golden?.status ?? "") }.count
        let unavailable = cases.count - same - changed
        print("golden 一致 \(same)，有变化待核对 \(changed)，缺失或未比 \(unavailable)")
        if unavailable > 0 { return 1 }
    }
    return failed > 0 ? 1 : 0
}

do {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["--self-test"] { try replaySelfTest() }
    else if args.first == "--desktop-1x" {
        guard args.count == 3 else { throw ReplayError(usage) }
        try checkDesktopImage(args[1], url: URL(fileURLWithPath: args[2]))
    }
    else if args == ["--help"] { print(usage) }
    else { exit(try run(Options(args))) }
} catch {
    fputs("Replay: \(error)\n", stderr)
    exit(1)
}

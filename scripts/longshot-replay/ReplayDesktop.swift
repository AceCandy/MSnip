import Foundation

/// 对应 matrix.sh 的 1× 实机刻度页、990 点宽的选区和带行号的测试文档。
/// 滚轮行距、窗口位置或浏览器缩放改变时须重新测量。文本接缝仍由矩阵的行号识别核对。
struct DesktopFixture {
    let height: Int
    let rulerPageTop: Int?
    let hiddenTop: Int

    init(_ name: String) throws {
        let fields = name.split(separator: "-", omittingEmptySubsequences: false)
        guard fields.count == 3, ["textedit", "terminal", "chrome"].contains(fields[0]),
              ["full", "short"].contains(fields[1]) else { throw ReplayError("未知的 1× 实机用例 \(name)") }
        let full = fields[1] == "full", terminal = fields[0] == "terminal"
        // 终端按 15 px 行高取整。这四段向下的事件数分别是 150、26、30、44。
        let distance: Int
        switch fields[2] {
        case "gentle": distance = 150 * (terminal ? 30 : 12)
        case "fast":   distance = 26 * (terminal ? 225 : 150)
        case "updown": distance = 30 * (terminal ? 135 : 90)
        case "uptop":  distance = 44 * (terminal ? 135 : 90)
        default: throw ReplayError("未知的实机滚法 \(fields[2])")
        }
        height = (full ? 700 : 100) + distance
        // 先下滚 16 步再上滚 14 步的用例从 180 px 起。整块选区上沿切到吸顶栏的最后 20 行。
        rulerPageTop = fields[0] == "chrome" ? (full ? 33 : 333) + (fields[2] == "updown" ? 180 : 0) : nil
        hiddenTop = full ? 20 : 0
    }

    func verifySize(width: Int, height actual: Int) throws {
        guard width == 990, actual == height else { throw ReplayError("图为 \(width) × \(actual) px，应为 990 × \(height) px") }
    }
}

func checkDesktopImage(_ name: String, url: URL) throws {
    let fixture = try DesktopFixture(name), image = try readImage(url)
    try fixture.verifySize(width: image.width, height: image.height)
    if let top = fixture.rulerPageTop {
        let audit = RulerAudit(ruler: ReplayRuler(x: 250, scale: 1), kind: "effects", pageTop: top, output: try Raster(image))
        try audit.verifyDesktopRows(hiddenTop: fixture.hiddenTop)
    }
    print("✅ \(name)\t990 × \(image.height) px\t" + (fixture.rulerPageTop == nil ? "覆盖范围通过" : "覆盖范围和逐行刻度通过"))
}

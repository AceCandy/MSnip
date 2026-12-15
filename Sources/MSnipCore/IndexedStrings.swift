import CryptoKit
import Foundation

/// 打包时按中文键的 UTF-8 顺序排列，每条以 NUL 结束。只保存一份字节和各条起点。
package struct IndexedStrings: Sendable {
    private let bytes: [UInt8]
    private let offsets: [Int]

    package static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).withUnsafeBytes { Data($0).base64EncodedString() }
    }

    /// 摘要随主程序编译。先核对压缩数据，再解压，以免混用相同条数、不同顺序的旧资源。
    package init?(compressed: Data, digest: String, count: Int) {
        guard Self.digest(compressed) == digest,
              let raw = try? (compressed as NSData).decompressed(using: .lzma) as Data,
              count > 0, count <= raw.count / 2, raw.last == 0,
              String(data: raw, encoding: .utf8) != nil else { return nil }
        let bytes = Array(raw)
        var starts = [0]
        starts.reserveCapacity(count + 1)
        for i in bytes.indices where bytes[i] == 0 {
            guard i > 0, bytes[i - 1] != 0 else { return nil }
            starts.append(i + 1)
        }
        guard starts.count == count + 1 else { return nil }
        self.bytes = bytes
        offsets = starts
    }

    package subscript(_ id: Int) -> String? {
        guard id >= 0, id < offsets.count - 1 else { return nil }
        return String(decoding: bytes[offsets[id]..<(offsets[id + 1] - 1)], as: UTF8.self)
    }
}

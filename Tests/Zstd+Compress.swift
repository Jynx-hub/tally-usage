import Foundation
import libzstd

/// Tally only ever reads zstd; the tests need to write some.
enum Zstd {
    static func compress(_ data: Data) -> Data {
        var out = Data(count: ZSTD_compressBound(data.count))
        let capacity = out.count
        let size = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { ZSTD_compress(dst.baseAddress, capacity, $0.baseAddress, $0.count, 3) }
        }
        return out.prefix(size)
    }
}

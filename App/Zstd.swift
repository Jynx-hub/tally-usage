import Foundation
import libzstd

/// Streams a `.zst` file as plain bytes. macOS can't decompress zstd itself.
final class ZstdReader {
    private let file: FileHandle
    private let stream: OpaquePointer
    private var input = Data()
    private var position = 0
    /// True when the file is damaged, cut short or can't be read.
    private(set) var failed = false
    private var midFrame = false

    convenience init?(path: String) { self.init(file: FileHandle(forReadingAtPath: path)) }

    init?(file: FileHandle?) {
        guard let file, let stream = ZSTD_createDStream() else { return nil }
        self.file = file
        self.stream = stream
    }

    deinit {
        ZSTD_freeDStream(stream)
        try? file.close()
    }

    /// The next piece of the file, or nil at the end.
    func next() -> Data? {
        var out = Data(count: 4 << 20)
        var written = 0
        while written == 0 {
            if position == input.count {
                // The pool frees FileHandle's autoreleased Data as soon as `input` lets go of it.
                input = autoreleasepool {
                    do { return try file.read(upToCount: 1 << 20) ?? Data() } catch { failed = true; return Data() }
                }
                position = 0
                if input.isEmpty {
                    failed = failed || midFrame
                    return nil
                }
            }
            let size = out.count
            let status = out.withUnsafeMutableBytes { dst in
                input.withUnsafeBytes { src in
                    var o = ZSTD_outBuffer(dst: dst.baseAddress, size: size, pos: 0)
                    var i = ZSTD_inBuffer(src: src.baseAddress, size: src.count, pos: position)
                    let status = ZSTD_decompressStream(stream, &o, &i)
                    position = i.pos
                    written = o.pos
                    return status
                }
            }
            if ZSTD_isError(status) != 0 {
                failed = true
                return nil
            }
            midFrame = status != 0
        }
        return out.prefix(written)
    }
}

import Foundation
import Compression

/// Decodes the first rows of a non-interlaced 8-bit RGBA PNG, from a file that may be cut short.
/// Enough for the reading line near the top of NIWA's chart without downloading the whole image.
enum PNGRows {
    struct Image {
        let width: Int
        /// Unfiltered rows, 4 bytes (R, G, B, A) per pixel.
        let rows: [[UInt8]]
    }

    enum Failure: Error { case notPNG, noIDAT, unsupported(String), tooShort(rows: Int) }

    /// The IDAT data in [bytes], which starts at a chunk boundary: the PNG signature (a whole
    /// file) or a chunk's length field (a range starting at the first IDAT). [width] is needed when
    /// there's no IHDR (a range).
    static func idat(_ bytes: Data) throws -> (width: Int?, zlib: Data) {
        var width: Int?
        var pos = 0
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        if bytes.count >= 8 && Array(bytes.prefix(8)) == signature { pos = 8 }
        var zlib = Data()
        while pos + 8 <= bytes.count {
            let b = bytes.startIndex + pos
            let length = Int(bytes[b]) << 24 | Int(bytes[b + 1]) << 16 | Int(bytes[b + 2]) << 8 | Int(bytes[b + 3])
            let type = String(decoding: bytes[(b + 4)..<(b + 8)], as: UTF8.self)
            let start = pos + 8
            let end = min(start + length, bytes.count)  // the last chunk may be cut short
            let body = bytes[(bytes.startIndex + start)..<(bytes.startIndex + end)]
            switch type {
            case "IHDR":
                let h = Array(body)
                guard h.count >= 13 else { throw Failure.notPNG }
                width = Int(h[0]) << 24 | Int(h[1]) << 16 | Int(h[2]) << 8 | Int(h[3])
                // Bit depth 8, colour type 6 (RGBA), no interlace.
                guard h[8] == 8, h[9] == 6, h[12] == 0 else { throw Failure.unsupported("depth \(h[8]) type \(h[9]) interlace \(h[12])") }
            case "IDAT":
                zlib.append(body)
            default:
                if !zlib.isEmpty { return (width, zlib) }  // IDATs are consecutive; past them now
            }
            pos = start + length + 4  // + CRC (not checked)
        }
        guard !zlib.isEmpty else { throw Failure.noIDAT }
        return (width, zlib)
    }

    /// Inflates as much of [zlib] as there is and unfilters the first [count] rows.
    static func rows(zlib: Data, width: Int, count: Int) throws -> Image {
        let stride = width * 4
        let needed = count * (stride + 1)
        let raw = inflate(zlib.dropFirst(2), limit: needed)  // dropFirst(2): the zlib header; Apple's ZLIB is raw deflate
        guard raw.count >= needed else { throw Failure.tooShort(rows: raw.count / (stride + 1)) }

        var rows: [[UInt8]] = []
        var previous = [UInt8](repeating: 0, count: stride)
        for r in 0..<count {
            let base = r * (stride + 1)
            let filter = raw[base]
            var row = Array(raw[(base + 1)...(base + stride)])
            for i in 0..<stride {
                let a = i >= 4 ? Int(row[i - 4]) : 0
                let b = Int(previous[i])
                let c = i >= 4 ? Int(previous[i - 4]) : 0
                let x = Int(row[i])
                let v: Int
                switch filter {
                case 0: v = x
                case 1: v = x + a
                case 2: v = x + b
                case 3: v = x + (a + b) / 2
                case 4:
                    let p = a + b - c, pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
                    v = x + (pa <= pb && pa <= pc ? a : pb <= pc ? b : c)
                default: throw Failure.unsupported("filter \(filter)")
                }
                row[i] = UInt8(truncatingIfNeeded: v)
            }
            rows.append(row)
            previous = row
        }
        return Image(width: width, rows: rows)
    }

    /// Raw-deflate decompression that stops at [limit] bytes or when the input runs out (a cut-short
    /// stream is fine: whatever decoded so far is returned).
    private static func inflate(_ input: Data, limit: Int) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(limit)
        let input = [UInt8](input)
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return [] }
        defer { compression_stream_destroy(stream) }
        let chunk = 65_536
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { buffer.deallocate() }
        input.withUnsafeBufferPointer { src in
            stream.pointee.src_ptr = src.baseAddress!
            stream.pointee.src_size = src.count
            while out.count < limit {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = chunk
                // No FINALIZE flag: the stream may be cut short, so never ask it to end.
                let status = compression_stream_process(stream, 0)
                let produced = chunk - stream.pointee.dst_size
                out.append(contentsOf: UnsafeBufferPointer(start: buffer, count: produced))
                if status != COMPRESSION_STATUS_OK || produced == 0 { break }
            }
        }
        return out
    }
}

import Compression
import Foundation

/// Minimal ZIP support for Office files (DOCX, XLSX are ZIP packages of XML).
/// Writes uncompressed ("stored") entries; reads stored and deflated entries.
enum ZipArchive {
    struct Entry: Equatable {
        var path: String
        var data: Data
    }

    enum ZipError: Error, LocalizedError {
        case notAZip, corrupt(String), unsupported(String)
        var errorDescription: String? {
            switch self {
            case .notAZip: "The file is not a ZIP package."
            case .corrupt(let what): "The ZIP package is damaged: \(what)."
            case .unsupported(let what): "Unsupported ZIP feature: \(what)."
            }
        }
    }

    // MARK: Writing

    static func make(_ entries: [Entry], date: Date = .now) -> Data {
        var out = Data()
        var central = Data()
        let (dosTime, dosDate) = dosDateTime(date)
        for entry in entries {
            let name = Data(entry.path.utf8)
            let crc = crc32(entry.data)
            let offset = UInt32(out.count)
            // Local file header
            out.append(le32(0x04034b50)); out.append(le16(20)); out.append(le16(0x0800)) // UTF-8 names
            out.append(le16(0)); out.append(le16(dosTime)); out.append(le16(dosDate))
            out.append(le32(crc)); out.append(le32(UInt32(entry.data.count))); out.append(le32(UInt32(entry.data.count)))
            out.append(le16(UInt16(name.count))); out.append(le16(0))
            out.append(name); out.append(entry.data)
            // Central directory header
            central.append(le32(0x02014b50)); central.append(le16(20)); central.append(le16(20)); central.append(le16(0x0800))
            central.append(le16(0)); central.append(le16(dosTime)); central.append(le16(dosDate))
            central.append(le32(crc)); central.append(le32(UInt32(entry.data.count))); central.append(le32(UInt32(entry.data.count)))
            central.append(le16(UInt16(name.count))); central.append(le16(0)); central.append(le16(0))
            central.append(le16(0)); central.append(le16(0)); central.append(le32(0)); central.append(le32(offset))
            central.append(name)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        out.append(le32(0x06054b50)); out.append(le16(0)); out.append(le16(0))
        out.append(le16(UInt16(entries.count))); out.append(le16(UInt16(entries.count)))
        out.append(le32(UInt32(central.count))); out.append(le32(centralOffset)); out.append(le16(0))
        return out
    }

    // MARK: Reading

    static let maxUnpacked = 200 * 1_048_576

    /// Reads every entry. Throws on damaged packages or CRC mismatches.
    static func read(_ data: Data) throws -> [Entry] {
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else { throw ZipError.notAZip }
        var eocd = -1
        var i = bytes.count - 22
        while i >= max(0, bytes.count - 65_557) {
            if u32(bytes, i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notAZip }
        let count = Int(u16(bytes, eocd + 10))
        var p = Int(u32(bytes, eocd + 16))
        var entries: [Entry] = []
        var total = 0
        for _ in 0..<count {
            guard p + 46 <= bytes.count, u32(bytes, p) == 0x02014b50 else { throw ZipError.corrupt("central directory") }
            let method = u16(bytes, p + 10)
            let crc = u32(bytes, p + 16)
            let compressed = Int(u32(bytes, p + 20))
            let size = Int(u32(bytes, p + 24))
            // A tiny file can claim to unpack to gigabytes.
            total += max(size, compressed)
            guard total <= maxUnpacked else { throw ZipError.unsupported("contents larger than \(maxUnpacked / 1_048_576) MB") }
            let nameLength = Int(u16(bytes, p + 28)), extraLength = Int(u16(bytes, p + 30)), commentLength = Int(u16(bytes, p + 32))
            let localOffset = Int(u32(bytes, p + 42))
            guard p + 46 + nameLength <= bytes.count else { throw ZipError.corrupt("name") }
            let name = String(decoding: bytes[(p + 46)..<(p + 46 + nameLength)], as: UTF8.self)
            p += 46 + nameLength + extraLength + commentLength

            guard localOffset + 30 <= bytes.count, u32(bytes, localOffset) == 0x04034b50 else { throw ZipError.corrupt("local header") }
            let start = localOffset + 30 + Int(u16(bytes, localOffset + 26)) + Int(u16(bytes, localOffset + 28))
            guard start + compressed <= bytes.count else { throw ZipError.corrupt("entry data") }
            let raw = Data(bytes[start..<(start + compressed)])
            let content: Data
            switch method {
            case 0: content = raw
            case 8: content = try inflate(raw, expectedSize: size)
            default: throw ZipError.unsupported("compression method \(method)")
            }
            if name.hasSuffix("/") { continue }
            guard crc32(content) == crc else { throw ZipError.corrupt("checksum of \(name)") }
            entries.append(Entry(path: name, data: content))
        }
        return entries
    }

    private static func inflate(_ data: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        guard !data.isEmpty else { throw ZipError.corrupt("deflate stream") }
        var output = Data(count: expectedSize)
        let written = output.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, expectedSize,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else { throw ZipError.corrupt("deflate stream") }
        return output
    }

    // MARK: Helpers

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data { crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFFFFFF
    }

    private static func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        let day = UInt16(max(0, (c.year ?? 1980) - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        return (time, day)
    }

    private static func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    private static func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
}

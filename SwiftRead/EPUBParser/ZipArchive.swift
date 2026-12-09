import Foundation
import Compression

/// 轻量、只读的 ZIP 读取器，用于解包 EPUB（支持 store / deflate，支持 UTF-8 文件名）。
/// 打开时只解析中央目录，内容按需解压，避免一次性展开整本书。
final class ZipArchive {
    struct Entry {
        let name: String
        let compressionMethod: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    enum ZipError: LocalizedError {
        case notAZipFile
        case unsupported
        case entryNotFound(String)
        case decompressionFailed

        var errorDescription: String? {
            switch self {
            case .notAZipFile: return "不是有效的 EPUB（ZIP）文件"
            case .unsupported: return "压缩格式不受支持"
            case .entryNotFound(let name): return "EPUB 中缺少文件：\(name)"
            case .decompressionFailed: return "解压失败"
            }
        }
    }

    private let data: Data
    private(set) var entries: [String: Entry] = [:]
    private let nameList: [String]

    init(url: URL) throws {
        guard let fileData = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw ZipError.notAZipFile
        }
        self.data = fileData
        let parsed = try Self.parseCentralDirectory(data: fileData)
        self.entries = parsed.entries
        self.nameList = parsed.names

        if entries.isEmpty {
            // 少数 EPUB 只包含 store 条目且缺少中央目录信息，这里做一次兜底校验
            throw ZipError.notAZipFile
        }
    }

    func contains(_ name: String) -> Bool {
        entries[normalized(name)] != nil
    }

    var allNames: [String] { nameList }

    func data(for name: String) throws -> Data {
        let key = normalized(name)
        guard let entry = entries[key]
            ?? entries.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })?.value else {
            throw ZipError.entryNotFound(name)
        }
        return try extract(entry)
    }

    func string(for name: String) throws -> String {
        let raw = try data(for: name)
        if let text = String(data: raw, encoding: .utf8) { return text }
        if let text = String(data: raw, encoding: TextEncodingDetector.gb18030) { return text }
        return String(data: raw, encoding: .isoLatin1) ?? ""
    }

    private func normalized(_ name: String) -> String {
        var value = name
        while value.hasPrefix("/") { value.removeFirst() }
        return value.removingPercentEncoding ?? value
    }

    private func extract(_ entry: Entry) throws -> Data {
        let offset = entry.localHeaderOffset
        guard offset + 30 <= data.count, readUInt32(offset) == 0x04034b50 else {
            throw ZipError.unsupported
        }
        let nameLength = Int(readUInt16(offset + 26))
        let extraLength = Int(readUInt16(offset + 28))
        let dataStart = offset + 30 + nameLength + extraLength
        guard dataStart + entry.compressedSize <= data.count else { throw ZipError.unsupported }
        let compressed = data.subdata(in: dataStart..<(dataStart + entry.compressedSize))

        switch entry.compressionMethod {
        case 0:
            return compressed
        case 8:
            return try inflate(compressed, expectedSize: entry.uncompressedSize)
        default:
            throw ZipError.unsupported
        }
    }

    private func inflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        guard expectedSize > 0 else { return Data() }
        var output = [UInt8](repeating: 0, count: expectedSize)
        let written = compressed.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
            guard let base = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_decode_buffer(&output,
                                             expectedSize,
                                             base,
                                             compressed.count,
                                             nil,
                                             COMPRESSION_ZLIB)
        }
        guard written > 0 else { throw ZipError.decompressionFailed }
        return Data(output[0..<written])
    }

    private func readUInt16(_ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 1 < data.count else { return 0 }
        return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32(_ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 3 < data.count else { return 0 }
        return UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func parseCentralDirectory(data: Data) throws -> (entries: [String: Entry], names: [String]) {
        guard data.count > 22 else { throw ZipError.notAZipFile }
        let minEOCD = 22
        let maxComment = 65535
        let searchStart = max(0, data.count - minEOCD - maxComment)
        var eocdOffset = -1
        var scan = data.count - minEOCD

        func u32(_ offset: Int) -> UInt32 {
            guard offset >= 0, offset + 3 < data.count else { return 0 }
            return UInt32(data[offset])
                | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16)
                | (UInt32(data[offset + 3]) << 24)
        }

        func u16(_ offset: Int) -> UInt16 {
            guard offset >= 0, offset + 1 < data.count else { return 0 }
            return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
        }

        while scan >= searchStart {
            if u32(scan) == 0x06054b50 {
                eocdOffset = scan
                break
            }
            scan -= 1
        }
        guard eocdOffset >= 0 else { throw ZipError.notAZipFile }

        let totalEntries = Int(u16(eocdOffset + 10))
        let centralOffset = Int(u32(eocdOffset + 16))
        guard centralOffset > 0, centralOffset < data.count else { throw ZipError.notAZipFile }

        var entries: [String: Entry] = [:]
        var names: [String] = []
        var cursor = centralOffset

        for _ in 0..<totalEntries {
            guard cursor + 46 <= data.count, u32(cursor) == 0x02014b50 else { break }
            let method = u16(cursor + 10)
            let compressedSize = Int(u32(cursor + 20))
            let uncompressedSize = Int(u32(cursor + 24))
            let nameLength = Int(u16(cursor + 28))
            let extraLength = Int(u16(cursor + 30))
            let commentLength = Int(u16(cursor + 32))
            let localOffset = Int(u32(cursor + 42))
            let nameStart = cursor + 46
            guard nameStart + nameLength <= data.count else { break }
            let nameData = data.subdata(in: nameStart..<(nameStart + nameLength))
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""

            if !name.isEmpty, name.hasSuffix("/") == false {
                var normalizedName = name
                while normalizedName.hasPrefix("/") { normalizedName.removeFirst() }
                let entry = Entry(name: normalizedName,
                                  compressionMethod: method,
                                  compressedSize: compressedSize,
                                  uncompressedSize: uncompressedSize,
                                  localHeaderOffset: localOffset)
                entries[normalizedName] = entry
                names.append(normalizedName)
            }
            cursor = nameStart + nameLength + extraLength + commentLength
        }

        return (entries, names)
    }
}

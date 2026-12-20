import Foundation
import zlib

/// 압축하지 않고 묶기만 하는 ZIP. 파일을 조금씩 읽어 쓴다.
///
/// iOS가 주는 방법(`NSFileCoordinator`의 `.forUploading`)은 묶을 파일을 폴더에 모두 펼쳐 두어야 해서 빈 공간이
/// 두 배로 들고, 한글 이름이 UTF-8이라는 표시를 남기지 않아 애플이 아닌 곳에서 이름이 깨진다.
final class ZipWriter {
    private struct Entry {
        let name: Data
        let crc: UInt32
        let size: UInt64
        let offset: UInt64
    }

    private let handle: FileHandle
    private let time: (time: UInt16, date: UInt16)
    private var entries: [Entry] = []
    private var offset: UInt64 = 0

    /// `date`는 ZIP에 적히는 파일의 수정 시각이다. ZIP에는 시간대가 없어 기기의 시계로 적는다.
    init(url: URL, date: Date) throws {
        try Data().write(to: url, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: url)
        time = Self.dosTime(date)
    }

    deinit { try? handle.close() }

    /// `path`는 폴더를 "/"로 나눈 이름이다. 겹치지 않는 이름을 주어야 한다.
    func add(_ file: URL, as path: String) throws {
        let source = try FileHandle(forReadingFrom: file)
        defer { try? source.close() }
        let size = try source.seekToEnd()
        try source.seek(toOffset: 0)

        let name = Data(path.utf8)
        let start = offset
        try write(localHeader(name: name, crc: 0, size: size))
        var crc: UInt = 0
        var copied: UInt64 = 0
        while true {
            try Task.checkCancellation()
            let chunk = try autoreleasepool { try source.read(upToCount: 1 << 20) ?? Data() }
            if chunk.isEmpty { break }
            crc = chunk.withUnsafeBytes { crc32(crc, $0.bindMemory(to: UInt8.self).baseAddress, uInt(chunk.count)) }
            copied += UInt64(chunk.count)
            try write(chunk)
        }
        guard copied == size else { throw CocoaError(.fileReadCorruptFile) }

        let entry = Entry(name: name, crc: UInt32(crc), size: size, offset: start)
        // 내용을 다 읽어야 아는 확인 값(CRC)을 앞의 머리말에 채운다.
        try handle.seek(toOffset: start)
        try handle.write(contentsOf: localHeader(name: name, crc: entry.crc, size: size))
        try handle.seek(toOffset: offset)
        entries.append(entry)
    }

    func finish() throws {
        let start = offset
        for entry in entries { try write(centralHeader(entry)) }
        let size = offset - start
        let count = UInt64(entries.count)

        if count >= 0xFFFF || size >= Self.max32 || start >= Self.max32 {
            let end = offset
            var record = Data()
            record.append32(0x0606_4B50)
            record.append64(44)
            record.append16(45)
            record.append16(45)
            record.append32(0)
            record.append32(0)
            for value in [count, count, size, start] { record.append64(value) }
            record.append32(0x0706_4B50)
            record.append32(0)
            record.append64(end)
            record.append32(1)
            try write(record)
        }
        var record = Data()
        record.append32(0x0605_4B50)
        record.append32(0)
        for _ in 0..<2 { record.append16(UInt16(min(count, 0xFFFF))) }
        record.append32(UInt32(min(size, Self.max32)))
        record.append32(UInt32(min(start, Self.max32)))
        record.append16(0)
        try write(record)
        try handle.close()
    }

    private static let max32: UInt64 = 0xFFFF_FFFF

    private func write(_ data: Data) throws {
        try handle.write(contentsOf: data)
        offset += UInt64(data.count)
    }

    private func localHeader(name: Data, crc: UInt32, size: UInt64) -> Data {
        var extra = Data()
        if size >= Self.max32 {
            extra.append16(1)
            extra.append16(16)
            extra.append64(size)
            extra.append64(size)
        }
        var header = Data()
        header.append32(0x0403_4B50)
        appendCommon(to: &header, name: name, crc: crc, size: size, extra: extra)
        return header + name + extra
    }

    private func centralHeader(_ entry: Entry) -> Data {
        var values: [UInt64] = []
        if entry.size >= Self.max32 { values += [entry.size, entry.size] }
        if entry.offset >= Self.max32 { values.append(entry.offset) }
        var extra = Data()
        if !values.isEmpty {
            extra.append16(1)
            extra.append16(UInt16(values.count * 8))
            for value in values { extra.append64(value) }
        }
        var header = Data()
        header.append32(0x0201_4B50)
        header.append16(45)
        appendCommon(to: &header, name: entry.name, crc: entry.crc, size: entry.size, extra: extra)
        for _ in 0..<3 { header.append16(0) }
        header.append32(0)
        header.append32(UInt32(min(entry.offset, Self.max32)))
        return header + entry.name + extra
    }

    private func appendCommon(to header: inout Data, name: Data, crc: UInt32, size: UInt64, extra: Data) {
        header.append16(45)
        // 이름이 UTF-8이라는 표시.
        header.append16(1 << 11)
        header.append16(0)
        header.append16(time.time)
        header.append16(time.date)
        header.append32(crc)
        for _ in 0..<2 { header.append32(UInt32(min(size, Self.max32))) }
        header.append16(UInt16(name.count))
        header.append16(UInt16(extra.count))
    }

    private static func dosTime(_ date: Date) -> (UInt16, UInt16) {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = min(max(parts.year! - 1980, 0), 127)
        return (
            UInt16(parts.hour! << 11 | parts.minute! << 5 | parts.second! / 2),
            UInt16(year << 9 | parts.month! << 5 | parts.day!)
        )
    }
}

private extension Data {
    mutating func append16(_ value: UInt16) { append(littleEndian: value) }
    mutating func append32(_ value: UInt32) { append(littleEndian: value) }
    mutating func append64(_ value: UInt64) { append(littleEndian: value) }

    private mutating func append(littleEndian value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}

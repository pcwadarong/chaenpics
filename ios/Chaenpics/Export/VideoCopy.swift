import AVFoundation
import UniformTypeIdentifiers

/// 동영상의 사본을 만든다. 화면과 소리는 다시 압축하지 않고, 받은 파일은 읽기만 한다.
enum VideoCopy {
    /// 위치를 빼면 화면과 소리 트랙, 찍은 날만 남긴다. 자막과 시간별 정보 트랙에도 좌표가 들어갈 수 있고 이름은 카메라마다 다르다.
    static func rewrite(_ url: URL, to copy: URL, date: ShotTime?, removesLocation: Bool) async throws {
        let original = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let asset = removesLocation ? try await pictureAndSound(of: original) : original
        guard let type = UTType(filenameExtension: url.pathExtension).map({ AVFileType($0.identifier) }),
              let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough),
              session.supportedFileTypes.contains(type)
        else { throw ExportCopyError.unsupported }
        let sourceCreation = try MovieFile(url).creationTime()
        session.metadata = try await metadata(for: original, type: type, date: date, removesLocation: removesLocation)
        session.outputURL = copy
        session.outputFileType = type
        try await run(session)
        // 공간이 모자라면 화면이 하나도 없는 파일을 만들고도 끝났다고 한다.
        guard try await isComplete(copy, comparedTo: original) else { throw ExportCopyError.notApplied }
        try await finish(copy, sourceCreation: sourceCreation, date: date, removesLocation: removesLocation)
    }

    /// 사본에 적을 정보. 위치를 빼면 찍은 날만 남기고, 바꾼 날짜가 있으면 그 날짜로 적는다.
    static func metadata(for original: AVAsset, type: AVFileType, date: ShotTime?, removesLocation: Bool) async throws -> [AVMetadataItem] {
        var items = try await metadata(of: original)
        if removesLocation {
            items = try await items.filter(isCreationDate).asyncCompactMap { item in
                // 날짜 자리에 다른 글이 있으면 옮기지 않는다.
                guard let text = try await item.load(.stringValue), isDateText(text) else { return nil }
                return creationDate(text, in: type)
            }
        }
        if let date {
            items.removeAll(where: isCreationDate)
            items.append(creationDate(date.quickTimeText, in: type))
        }
        return items
    }

    /// 다 쓴 사본의 만든 시각을 맞추고, 위치를 뺐으면 화면과 소리, 찍은 날 말고 남은 것이 없는지 본다.
    static func finish(_ copy: URL, sourceCreation: UInt64, date: ShotTime?, removesLocation: Bool) async throws {
        // 내보내면 만든 시각이 지금으로 바뀐다. 날짜를 바꾸지 않았으면 원본의 값을 다시 적는다.
        try MovieFile(copy).setCreationTime(date.map { MovieFile.movieTime(of: $0.date) } ?? sourceCreation)
        if removesLocation {
            let kept = try await metadata(of: AVURLAsset(url: copy))
            let texts = try await kept.asyncCompactMap { try await $0.load(.stringValue) ?? "" }
            guard kept.allSatisfy(isCreationDate), texts.allSatisfy(isDateText), try MovieFile(copy).hasOnlyPictureAndSound()
            else { throw ExportCopyError.otherInfoRemains }
        }
    }

    /// 표에 적힌 샘플이 모두 파일에 있고, 화면 트랙마다 압축된 화면의 바이트 수와 길이가 원본과 같고, 소리 트랙이 비지 않았는지.
    /// 소리는 내보낼 때 앞뒤의 조각 몇 개가 바뀔 수 있어 길이만 0.1초 안에서 맞춘다.
    static func isComplete(_ copy: URL, comparedTo original: AVAsset) async -> Bool {
        guard (try? MovieFile(copy).hasAllSamples()) == true else { return false }
        func tracks(_ asset: AVAsset) async throws -> [(type: AVMediaType, bytes: Int64, duration: Double)] {
            try await asset.load(.tracks).filter { [.video, .audio].contains($0.mediaType) }.asyncCompactMap { track in
                let (bytes, range) = try await track.load(.totalSampleDataLength, .timeRange)
                return (track.mediaType, bytes, range.duration.seconds)
            }
        }
        guard let before = try? await tracks(original), let after = try? await tracks(AVURLAsset(url: copy)),
              before.map(\.type) == after.map(\.type) else { return false }
        return zip(before, after).allSatisfy { before, after in
            after.bytes > 0 && abs(before.duration - after.duration) <= (before.type == .video ? 0.001 : 0.1)
                && (before.type != .video || before.bytes == after.bytes)
        }
    }

    private static func pictureAndSound(of original: AVAsset) async throws -> AVAsset {
        let composition = AVMutableComposition()
        for track in try await original.load(.tracks) where [.video, .audio].contains(track.mediaType) {
            let (range, transform, isEnabled) = try await track.load(.timeRange, .preferredTransform, .isEnabled)
            guard let copy = composition.addMutableTrack(withMediaType: track.mediaType, preferredTrackID: track.trackID)
            else { throw ExportCopyError.notApplied }
            try copy.insertTimeRange(range, of: track, at: range.start)
            // 세로로 찍은 화면을 바로 세우는 값이다.
            copy.preferredTransform = transform
            // 기기가 하나만 골라 재생하는 소리 트랙은 나머지가 꺼져 있다. 모두 켜면 겹쳐 들린다.
            copy.isEnabled = isEnabled
        }
        guard !composition.tracks.isEmpty else { throw ExportCopyError.unsupported }
        return composition
    }

    private static func metadata(of asset: AVAsset) async throws -> [AVMetadataItem] {
        try await asset.load(.availableMetadataFormats).asyncFlatMap { try await asset.loadMetadata(for: $0) }
    }

    private static func run(_ session: AVAssetExportSession) async throws {
        nonisolated(unsafe) let session = session
        await withTaskCancellationHandler {
            await session.export()
        } onCancel: {
            session.cancelExport()
        }
        try Task.checkCancellation()
        guard session.status == .completed else { throw session.error ?? ExportCopyError.notApplied }
    }

    private static func isCreationDate(_ item: AVMetadataItem) -> Bool {
        item.commonKey == .commonKeyCreationDate || item.identifier == .quickTimeMetadataCreationDate
    }

    /// "2026-10-02T14:37:00+0900"에 나오는 글자만 있고 날짜로 시작하는지.
    private static func isDateText(_ text: String) -> Bool {
        text.count <= 32 && text.wholeMatch(of: /\d{4}(-\d{2}(-\d{2}(T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:?\d{2})?)?)?)?/) != nil
    }

    private static func creationDate(_ text: String, in type: AVFileType) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = type == .mov ? .quickTimeMetadataCreationDate : .commonIdentifierCreationDate
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        item.value = text as NSString
        return item
    }
}

/// MOV와 MP4의 상자 구조. AVFoundation은 만든 시각을 정하지 못하고, 모르는 상자는 알려 주지 않아서 직접 읽는다.
struct MovieFile {
    private struct Box {
        let type: String
        let contentStart: UInt64
        let end: UInt64
    }

    private let url: URL

    init(_ url: URL) { self.url = url }

    /// 1904년부터 세는 초.
    static func movieTime(of date: Date) -> UInt64 { UInt64(max(0, date.timeIntervalSince1970 + 2_082_844_800)) }

    /// 상자마다 그 안에 있어도 되는 상자. 화면과 소리를 재생하는 데 쓰는 것과 날짜가 들어가는 `udta`, `meta`뿐이다.
    private static let playback: [String: Set<String>] = [
        "": ["ftyp", "wide", "free", "mdat", "moov"],
        "moov": ["mvhd", "trak", "udta", "meta"],
        "trak": ["tkhd", "edts", "tapt", "tref", "mdia"],
        "edts": ["elst"],
        "tapt": ["clef", "prof", "enof"],
        "mdia": ["mdhd", "elng", "hdlr", "minf"],
        "minf": ["vmhd", "smhd", "hdlr", "dinf", "stbl"],
        "stbl": ["stsd", "stts", "ctts", "cslg", "stss", "stps", "sdtp", "sgpd", "sbgp", "stsc", "stsz", "stz2", "stco", "co64"],
        "udta": ["date", "\u{FFFD}day", "meta"],
        "meta": ["hdlr", "keys", "ilst"],
    ]

    /// 상자를 끝까지 따라가 화면, 소리, 날짜 말고 다른 것이 없는지 본다. `meta`와 `udta` 안의 값은 AVFoundation으로 따로 읽는다.
    func hasOnlyPictureAndSound() throws -> Bool {
        try withHandle { handle in
            func isOnlyPlayback(_ parent: String, from start: UInt64, to end: UInt64) throws -> Bool {
                try boxes(handle, from: start, to: end).allSatisfy { box in
                    guard Self.playback[parent]?.contains(box.type) == true else { return false }
                    switch box.type {
                    case "hdlr" where parent == "mdia":
                        let kind = try read(handle, from: box.contentStart + 8, to: box.contentStart + 12)
                        return [Data("vide".utf8), Data("soun".utf8)].contains(kind)
                    case "free", "wide":
                        return try read(handle, from: box.contentStart, to: box.end).allSatisfy { $0 == 0 }
                    default:
                        return try Self.playback[box.type] == nil || isOnlyPlayback(box.type, from: box.contentStart, to: box.end)
                    }
                }
            }
            return try isOnlyPlayback("", from: 0, to: handle.seekToEnd())
        }
    }

    /// 표에 적힌 샘플이 모두 `mdat` 안에 있는지. 공간이 모자라면 표는 끝까지 쓰고 샘플의 바이트는 쓰지 못한 채 끝났다고 한다.
    /// 그래서 표에서 읽는 길이와 바이트 수는 원본과 같고, 샘플이 있어야 할 자리가 파일 밖이거나 다른 상자다.
    func hasAllSamples() throws -> Bool {
        try withHandle { handle in
            func children(_ parent: Box) throws -> [Box] { try boxes(handle, from: parent.contentStart, to: parent.end) }
            func content(_ boxes: [Box], _ type: String) throws -> Data? {
                try boxes.first { $0.type == type }.map { try read(handle, from: $0.contentStart, to: $0.end) }
            }
            let top = try topBoxes(handle)
            let samples = top.filter { $0.type == "mdat" }.map { $0.contentStart..<$0.end }
            var tables: [Box] = top.filter { $0.type == "moov" }
            for type in ["trak", "mdia", "minf", "stbl"] { tables = try tables.flatMap(children).filter { $0.type == type } }
            return try tables.allSatisfy { table in
                let boxes = try children(table)
                guard let sizes = try content(boxes, "stsz").flatMap(Self.sampleSizes) ?? content(boxes, "stz2").flatMap(Self.compactSampleSizes),
                      let chunks = try content(boxes, "stco").flatMap({ Self.chunkOffsets($0, size: 4) })
                          ?? content(boxes, "co64").flatMap({ Self.chunkOffsets($0, size: 8) }),
                      let runs = try content(boxes, "stsc").flatMap(Self.samplesPerChunk)
                else { return false }
                var next = 0, run = 0
                for (index, offset) in chunks.enumerated() {
                    // 청크 번호는 1부터 센다. 첫 청크 번호가 같거나 작은 마지막 줄이 이 청크의 샘플 수다.
                    while run + 1 < runs.count, runs[run + 1].firstChunk <= index + 1 { run += 1 }
                    guard run < runs.count, runs[run].firstChunk <= index + 1 else { return false }
                    let count = runs[run].count
                    guard next + count <= sizes.count else { return false }
                    let end = offset + sizes[next..<(next + count)].reduce(0, +)
                    guard samples.contains(where: { $0.contains(offset) && end <= $0.upperBound }) || count == 0 else { return false }
                    next += count
                }
                return next == sizes.count
            }
        }
    }

    /// 버전과 플래그 4바이트 뒤의 값들.
    private static func entries(_ data: Data, from start: Int, count: Int, size: Int) -> [UInt64]? {
        guard count >= 0, data.count >= start + count * size else { return nil }
        return (0..<count).map { data.subdata(in: (start + $0 * size)..<(start + ($0 + 1) * size)).number }
    }

    private static func sampleSizes(_ data: Data) -> [UInt64]? {
        guard data.count >= 12 else { return nil }
        let fixed = data.subdata(in: 4..<8).number, count = Int(data.subdata(in: 8..<12).number)
        return fixed > 0 ? Array(repeating: fixed, count: count) : entries(data, from: 12, count: count, size: 4)
    }

    private static func compactSampleSizes(_ data: Data) -> [UInt64]? {
        guard data.count >= 12 else { return nil }
        let field = Int(data[data.startIndex + 7]), count = Int(data.subdata(in: 8..<12).number)
        guard field == 4 else { return [8, 16].contains(field) ? entries(data, from: 12, count: count, size: field / 8) : nil }
        guard data.count >= 12 + (count + 1) / 2 else { return nil }
        return (0..<count).map { UInt64(data[data.startIndex + 12 + $0 / 2] >> ($0 % 2 == 0 ? 4 : 0) & 0x0F) }
    }

    private static func chunkOffsets(_ data: Data, size: Int) -> [UInt64]? {
        guard data.count >= 8 else { return nil }
        return entries(data, from: 8, count: Int(data.subdata(in: 4..<8).number), size: size)
    }

    private static func samplesPerChunk(_ data: Data) -> [(firstChunk: UInt64, count: Int)]? {
        guard data.count >= 8, let values = entries(data, from: 8, count: Int(data.subdata(in: 4..<8).number) * 3, size: 4)
        else { return nil }
        return stride(from: 0, to: values.count, by: 3).map { (values[$0], Int(values[$0 + 1])) }
    }

    func creationTime() throws -> UInt64 {
        try withHandle { handle in
            guard let header = try timeBoxes(handle).first(where: { $0.type == "mvhd" }) else { throw ExportCopyError.unsupported }
            return try read(handle, from: header.contentStart + 4, to: header.contentStart + 4 + timeSize(of: header, handle)).number
        }
    }

    /// 파일 크기를 바꾸지 않고 동영상과 트랙의 만든 시각 자리에 덮어쓴다.
    func setCreationTime(_ time: UInt64) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        for box in try timeBoxes(handle) {
            let size = try timeSize(of: box, handle)
            guard size == 8 || time <= UInt32.max else { throw ExportCopyError.notApplied }
            try handle.seek(toOffset: box.contentStart + 4)
            try handle.write(contentsOf: withUnsafeBytes(of: time.bigEndian) { Data($0.suffix(Int(size))) })
        }
    }

    private func withHandle<Value>(_ read: (FileHandle) throws -> Value) throws -> Value {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try read(handle)
    }

    private func topBoxes(_ handle: FileHandle) throws -> [Box] {
        let boxes = try boxes(handle, from: 0, to: handle.seekToEnd())
        guard boxes.contains(where: { $0.type == "moov" }) else { throw ExportCopyError.unsupported }
        return boxes
    }

    private func timeBoxes(_ handle: FileHandle) throws -> [Box] {
        func inside(_ parents: [Box], _ type: String) throws -> [Box] {
            try parents.flatMap { try boxes(handle, from: $0.contentStart, to: $0.end) }.filter { $0.type == type }
        }
        let movie = try topBoxes(handle).filter { $0.type == "moov" }
        let tracks = try inside(movie, "trak")
        return try inside(movie, "mvhd") + inside(tracks, "tkhd") + inside(inside(tracks, "mdia"), "mdhd")
    }

    /// 버전이 1이면 시각을 8바이트로, 0이면 4바이트로 적는다.
    private func timeSize(of box: Box, _ handle: FileHandle) throws -> UInt64 {
        try read(handle, from: box.contentStart, to: box.contentStart + 1).number == 1 ? 8 : 4
    }

    private func boxes(_ handle: FileHandle, from start: UInt64, to end: UInt64) throws -> [Box] {
        var boxes: [Box] = []
        var position = start
        while position + 8 <= end {
            let header = try read(handle, from: position, to: position + 8)
            var size = header.prefix(4).number
            var headerSize: UInt64 = 8
            switch size {
            case 0: size = end - position
            case 1:
                size = try read(handle, from: position + 8, to: position + 16).number
                headerSize = 16
            default: break
            }
            guard size >= headerSize, size <= end - position else { throw ExportCopyError.unsupported }
            boxes.append(Box(
                type: String(decoding: header.suffix(4), as: UTF8.self),
                contentStart: position + headerSize, end: position + size
            ))
            position += size
        }
        return boxes
    }

    private func read(_ handle: FileHandle, from start: UInt64, to end: UInt64) throws -> Data {
        // 빈 상자를 읽으면 nil을 주어 파일이 잘린 것과 구별되지 않는다.
        guard end > start else { return Data() }
        try handle.seek(toOffset: start)
        guard let data = try handle.read(upToCount: Int(end - start)), data.count == Int(end - start)
        else { throw ExportCopyError.unsupported }
        return data
    }
}

private extension Sequence {
    func asyncFlatMap<Value>(_ transform: (Element) async throws -> [Value]) async rethrows -> [Value] {
        var values: [Value] = []
        for element in self { values += try await transform(element) }
        return values
    }

    func asyncCompactMap<Value>(_ transform: (Element) async throws -> Value?) async rethrows -> [Value] {
        try await asyncFlatMap { try await transform($0).map { [$0] } ?? [] }
    }
}

private extension Data {
    /// 큰 자리부터 적은 수.
    var number: UInt64 { reduce(0) { $0 << 8 | UInt64($1) } }
}

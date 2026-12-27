import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 위치 빼기를 켰을 때 사진에 남기는 정보. 여기에 없는 것은 이름을 몰라도 빠진다.
/// 위치로 보이는 이름을 골라 빼면 회사마다 다른 이름이 나올 때마다 좌표가 남는다.
enum KeptImageInfo {
    private static let exif = "http://ns.adobe.com/exif/1.0/"
    private static let exifExtra = "http://cipa.jp/exif/1.0/"
    private static let tiff = "http://ns.adobe.com/tiff/1.0/"
    private static let photoshop = "http://ns.adobe.com/photoshop/1.0/"
    /// 애플과 어도비의 HDR 게인맵. 밝기를 어떻게 올릴지 적은 숫자와, 이어 붙인 사진이 게인맵이라는 표시다.
    /// 이름공간만 보면 지어낸 이름의 태그에 적은 글도 남아서, 이름과 값의 모양을 정해 둔다.
    private enum HDRValue { case number, boolean, version, auxiliaryType }
    private static let hdrNames: [String: [String: HDRValue]] = [
        "http://ns.apple.com/HDRGainMap/1.0/": ["HDRGainMapVersion": .number, "HDRGainMapHeadroom": .number],
        "http://ns.adobe.com/hdr-gain-map/1.0/": [
            "Version": .version, "GainMapMin": .number, "GainMapMax": .number, "Gamma": .number, "OffsetSDR": .number,
            "OffsetHDR": .number, "HDRCapacityMin": .number, "HDRCapacityMax": .number, "BaseRenditionIsHDR": .boolean,
        ],
        // ImageIO가 JPG에 이어 붙인 게인맵에 적는 픽셀 형식과 보조 사진의 종류.
        "http://ns.apple.com/pixeldatainfo/1.0/": ["NativeFormat": .number, "StoredFormat": .number, "AuxiliaryImageType": .auxiliaryType],
    ]
    private static let hdr = Set(hdrNames.keys)

    private static let names: [String: Set<String>] = [
        tiff: ["Make", "Model", "Orientation", "XResolution", "YResolution", "ResolutionUnit"],
        exif: [
            // 찍은 날과 시차. 초 아래 자리까지다.
            "DateTimeOriginal", "OffsetTimeOriginal", "SubsecTimeOriginal", "SubSecTimeOriginal",
            // 노출과 렌즈.
            "ExposureTime", "FNumber", "ExposureProgram", "ISOSpeedRatings", "ShutterSpeedValue", "ApertureValue",
            "BrightnessValue", "ExposureBiasValue", "MaxApertureValue", "MeteringMode", "LightSource", "Flash", "FocalLength",
            "FocalLengthIn35mmFilm", "ExposureMode", "WhiteBalance", "DigitalZoomRatio", "SensingMethod", "SceneCaptureType",
            // 색과 크기.
            "ColorSpace", "PixelXDimension", "PixelYDimension", "ComponentsConfiguration", "ExifVersion", "FlashPixVersion",
        ],
        exifExtra: ["PhotographicSensitivity", "SensitivityType", "LensMake", "LensModel", "LensSpecification"],
        // ImageIO가 EXIF의 찍은 날로 만드는 값.
        photoshop: ["DateCreated", "DateTimeOriginal"],
    ]

    /// EXIF 표의 번호. 위의 이름과 같은 값이다.
    private static let exifTags: Set<Int> = [
        0x010F, 0x0110, 0x0112, 0x011A, 0x011B, 0x0128, 0x0213, 0x8769,
        0x829A, 0x829D, 0x8822, 0x8827, 0x8830, 0x8832, 0x9000, 0x9003, 0x9011, 0x9101, 0x9201, 0x9202, 0x9203, 0x9204, 0x9205,
        0x9207, 0x9208, 0x9209, 0x920A, 0x9291, 0xA000, 0xA001, 0xA002, 0xA003, 0xA217, 0xA402, 0xA403, 0xA404, 0xA405, 0xA406,
        0xA432, 0xA433, 0xA434,
    ]
    /// TIFF에서 픽셀과 색을 읽는 데 필요한 번호. XMP(0x02BC)와 IPTC(0x83BB)는 내용을 따로 본다.
    private static let tiffTags: Set<Int> = exifTags.union([
        0x00FE, 0x0100, 0x0101, 0x0102, 0x0103, 0x0106, 0x010A, 0x0111, 0x0115, 0x0116, 0x0117, 0x011C, 0x013D, 0x013E, 0x013F,
        0x0140, 0x0142, 0x0143, 0x0144, 0x0145, 0x0152, 0x0153, 0x8773,
    ])

    /// 원본에서 남길 정보만 새로 적은 것.
    static func filtered(_ metadata: CGImageMetadata?) throws -> CGMutableImageMetadata {
        let kept = CGImageMetadataCreateMutable()
        for tag in tags(of: metadata) where isKept(tag) && isPlain(tag) {
            guard let namespace = CGImageMetadataTagCopyNamespace(tag), let prefix = CGImageMetadataTagCopyPrefix(tag),
                  let name = CGImageMetadataTagCopyName(tag), let value = CGImageMetadataTagCopyValue(tag),
                  // 값만 옮긴다. 원래 태그를 그대로 넣으면 딸린 설명(qualifier)도 따라온다.
                  let copy = CGImageMetadataTagCreate(namespace, prefix, name, CGImageMetadataTagGetType(tag), value)
            else { throw ExportCopyError.notApplied }
            CGImageMetadataRegisterNamespaceForPrefix(kept, namespace, prefix, nil)
            guard CGImageMetadataSetTagWithPath(kept, nil, "\(prefix):\(name)" as CFString, copy)
            else { throw ExportCopyError.notApplied }
        }
        // 정보가 하나도 없으면 ImageIO가 빈 XMP를 적고, 빈 XMP는 다시 읽을 수 없어 확인하지 못한다.
        if CGImageMetadataCopyTagMatchingImageProperty(kept, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation) == nil {
            CGImageMetadataSetValueMatchingImageProperty(kept, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, 1 as CFNumber)
        }
        return kept
    }

    /// HDR 게인맵의 정보만 새로 적은 XMP. 남길 것이 없으면 nil이다.
    /// 원본 XMP를 그대로 돌려주면 HDR 태그 아래의 구조나 XML 주석에 적힌 글도 따라간다.
    /// 원본의 칸 안에 적어야 해서 속성 형식 한 줄로 직접 쓴다. ImageIO로 적으면 줄바꿈과 들여쓰기가 붙어
    /// 한 줄로 짧게 적힌 원본(Ultra HDR의 hdrgm 등)보다 커진다.
    static func hdrOnly(_ xmp: Data) throws -> Data? {
        let metadata = CGImageMetadataCreateFromXMPData(xmp as CFData)
        let kept = tags(of: metadata).filter { hdr.contains(namespace(of: $0)) && isKept($0) && isPlain($0) }
        if kept.isEmpty { return nil }
        var prefixes: [String: String] = [:]
        var values = ""
        for tag in kept {
            guard let prefix = CGImageMetadataTagCopyPrefix(tag) as String?, let name = CGImageMetadataTagCopyName(tag) as String?,
                  let value = CGImageMetadataTagCopyValue(tag), prefixes[prefix, default: namespace(of: tag)] == namespace(of: tag)
            else { throw ExportCopyError.notApplied }
            prefixes[prefix] = namespace(of: tag)
            values += " \(prefix):\(name)=\"\(escaped("\(value)"))\""
        }
        let namespaces = prefixes.sorted { $0.key < $1.key }.map { " xmlns:\($0.key)=\"\(escaped($0.value))\"" }.joined()
        let text = #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">"#
            + #"<rdf:Description rdf:about=""\#(namespaces)\#(values)/></rdf:RDF></x:xmpmeta>"#
        return Data(text.utf8)
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func isOnlyKept(xmp: Data) -> Bool {
        if xmp.allSatisfy({ $0 == 0 || $0 == 0x20 }) { return true }
        // 읽지 못하는 XMP에는 무엇이 있는지 모른다.
        guard let metadata = CGImageMetadataCreateFromXMPData(xmp as CFData) else { return false }
        return tags(of: metadata).allSatisfy { isKept($0) && isPlain($0) }
    }

    /// ImageIO는 IPTC를 빼도 글자 종류(1:90)와 버전(2:0)을 적은 빈 칸을 만들고, 찍은 날이 있으면 날짜(2:55)와 시각(2:60)도 적는다.
    static func isOnlyKept(iptc: Data) -> Bool {
        let bytes = [UInt8](iptc)
        var position = 0
        while position < bytes.count, bytes[position...].contains(where: { $0 != 0 }) {
            guard position + 5 <= bytes.count, bytes[position] == 0x1C,
                  [[1, 90], [2, 0], [2, 55], [2, 60]].contains([bytes[position + 1], bytes[position + 2]]) else { return false }
            position += 5 + Int(bytes[position + 3]) << 8 + Int(bytes[position + 4])
        }
        return position <= bytes.count
    }

    /// EXIF나 TIFF의 표를 끝까지 읽어 남기기로 한 번호만 있는지 본다.
    static func isOnlyKept(exif bytes: Data, isTIFFFile: Bool = false) -> Bool {
        let isLittle = bytes.starts(with: [0x49, 0x49, 0x2A, 0])
        guard isLittle || bytes.starts(with: [0x4D, 0x4D, 0, 0x2A]) else { return false }
        func number(_ start: Int, _ count: Int) -> Int? {
            guard start >= 0, start + count <= bytes.count else { return nil }
            let part = bytes[start..<start + count]
            return (isLittle ? Array(part.reversed()) : Array(part)).reduce(0) { $0 << 8 | Int($1) }
        }
        func part(_ start: Int, _ length: Int) -> Data? {
            start + length <= bytes.count ? bytes.subdata(in: start..<start + length) : nil
        }
        func isKept(table start: Int, isRoot: Bool) -> Bool {
            guard let count = number(start, 2), number(start + 2 + count * 12, 4) == 0 else { return false }
            return (0..<count).allSatisfy { index in
                let entry = start + 2 + index * 12
                guard let tag = number(entry, 2), let length = number(entry + 4, 4), let value = number(entry + 8, 4)
                else { return false }
                switch tag {
                case 0x8769: return isRoot && isKept(table: value, isRoot: false)
                case AppleHDR.makerNoteTag: return !isRoot && part(value, length).map(AppleHDR.isOnlyBrightness) == true
                case 0x02BC where isTIFFFile && isRoot: return part(value, length).map(isOnlyKept(xmp:)) == true
                case 0x83BB where isTIFFFile && isRoot: return part(value, length).map(isOnlyKept(iptc:)) == true
                default: return (isTIFFFile && isRoot ? tiffTags : exifTags).contains(tag)
                }
            }
        }
        return number(4, 4).map { isKept(table: $0, isRoot: true) } ?? false
    }

    private static func isKept(_ tag: CGImageMetadataTag) -> Bool {
        let namespace = namespace(of: tag)
        let name = CGImageMetadataTagCopyName(tag) as String? ?? ""
        if let shape = hdrNames[namespace]?[name] {
            return CGImageMetadataTagCopyValue(tag).map { isHDRValue("\($0)", shape) } == true
        }
        return names[namespace]?.contains(name) == true
    }

    private static func isHDRValue(_ text: String, _ shape: HDRValue) -> Bool {
        func only(_ characters: String, upTo length: Int) -> Bool {
            !text.isEmpty && text.count <= length && text.allSatisfy(characters.contains)
        }
        return switch shape {
        // Double은 nan, inf 같은 글도 받아서 쓰는 글자를 먼저 본다. 1e999처럼 커서 무한대가 되는 숫자는 그대로 받는다.
        case .number: only("0123456789.+-eE", upTo: 32) && Double(text) != nil
        case .boolean: ["true", "false"].contains(text.lowercased())
        case .version: only("0123456789.", upTo: 16)
        // 게인맵을 찾는 데 쓰는 값이라 남기되, 다른 글을 적을 수 없게 정해진 값 하나만 받는다.
        case .auxiliaryType: text == "urn:com:apple:photo:2020:aux:hdrgainmap"
        }
    }

    /// 값이 글이나 숫자 하나이고 딸린 설명(qualifier)이 없는지. 구조와 qualifier에는 이름공간과 상관없이 무엇이든 넣을 수 있다.
    /// EXIF의 ISO나 렌즈 범위는 목록이라 항목마다 같은 기준으로 받는다. HDR 값은 하나짜리만 받는다.
    private static func isPlain(_ tag: CGImageMetadataTag) -> Bool {
        guard (CGImageMetadataTagCopyQualifiers(tag) as? [Any] ?? []).isEmpty else { return false }
        let value = CGImageMetadataTagCopyValue(tag)
        switch CGImageMetadataTagGetType(tag) {
        case .string: return value is String || value is NSNumber
        case .arrayOrdered, .arrayUnordered:
            return !hdr.contains(namespace(of: tag)) && (value as? [CGImageMetadataTag])?.allSatisfy { item in
                CGImageMetadataTagGetType(item) == .string && isPlain(item)
            } == true
        default: return false
        }
    }

    private static func namespace(of tag: CGImageMetadataTag) -> String { CGImageMetadataTagCopyNamespace(tag) as String? ?? "" }

    /// `iio`는 ImageIO가 읽으면서 붙이는 표시라 파일에는 없다.
    private static func tags(of metadata: CGImageMetadata?) -> [CGImageMetadataTag] {
        (metadata.flatMap(CGImageMetadataCopyTags) as? [CGImageMetadataTag] ?? [])
            .filter { CGImageMetadataTagCopyPrefix($0) as String? != "iio" }
    }
}

/// 아이폰이 게인맵을 얼마나 밝게 그릴지 제조사 정보에 적은 두 값. 게인맵만 남기면 HDR로 보이지 않는다.
/// 제조사 정보에는 다른 값도 많아서 통째로 남기지 않고, 이 두 값만 든 것을 새로 만든다.
struct AppleHDR {
    static let makerNoteTag = 0x927C
    private static let tags = [33, 48]
    private static let header = Data("Apple iOS\0\0\u{1}MM".utf8)
    private static let denominator = 1_000_000.0

    private let values: [(tag: Int, numerator: Int32)]

    /// 값이 하나도 없으면 nil이다.
    init?(_ source: CGImageSource) {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let maker = properties?[kCGImagePropertyMakerAppleDictionary] as? [String: Any]
        values = Self.tags.compactMap { tag in
            (maker?["\(tag)"] as? Double).flatMap { Int32(exactly: ($0 * Self.denominator).rounded()) }.map { (tag, $0) }
        }
        if values.isEmpty { return nil }
    }

    /// ImageIO로 새 그림을 쓸 때 넣는 제조사 칸. 이 두 값만 든다(편집한 그림 파일, `EditedImageFile`).
    var makerAppleDictionary: [String: Double] {
        Dictionary(uniqueKeysWithValues: values.map { ("\($0.tag)", Double($0.numerator) / Self.denominator) })
    }

    /// ImageIO가 쓴 EXIF에 이 두 값을 더한다. ImageIO로 두 값을 쓰면 ISO 같은 다른 정보가 빠진다.
    /// 앞의 바이트는 그대로 두고 촬영 정보 표만 뒤에 새로 적어, 다른 값의 자리가 바뀌지 않는다.
    func added(to exif: [UInt8]) -> [UInt8]? {
        func number(_ start: Int, _ count: Int) -> Int? {
            start + count <= exif.count ? exif[start..<start + count].reduce(0) { $0 << 8 | Int($1) } : nil
        }
        func entries(at table: Int) -> [[UInt8]]? {
            guard let count = number(table, 2), table + 2 + count * 12 <= exif.count else { return nil }
            return (0..<count).map { Array(exif[(table + 2 + $0 * 12)...].prefix(12)) }
        }
        guard exif.starts(with: [0x4D, 0x4D, 0, 0x2A]), let root = number(4, 4), let rootEntries = entries(at: root),
              let pointer = rootEntries.firstIndex(where: { $0.starts(with: Self.bytes(0x8769, 2)) }).map({ root + 2 + $0 * 12 + 8 }),
              let shooting = number(pointer, 4).flatMap(entries) else { return nil }

        let start = exif.count + exif.count % 2
        let note = [UInt8](Self.makerNote(values))
        let notePosition = start + 2 + (shooting.count + 1) * 12 + 4
        let added = Self.bytes(Self.makerNoteTag, 2) + Self.bytes(7, 2) + Self.bytes(note.count, 4) + Self.bytes(notePosition, 4)
        // 표의 항목은 번호 순서여야 한다.
        let table = (shooting + [added]).sorted { $0.lexicographicallyPrecedes($1) }
        var copy = exif + [UInt8](repeating: 0, count: start - exif.count)
        copy.replaceSubrange(pointer..<pointer + 4, with: Self.bytes(start, 4))
        return copy + Self.bytes(table.count, 2) + table.joined() + Self.bytes(0, 4) + note
    }

    /// 두 값을 읽어 다시 만들었을 때 바이트가 같은지 본다. 다른 번호나 남는 바이트가 있으면 다르다.
    static func isOnlyBrightness(_ note: Data) -> Bool {
        let bytes = [UInt8](note)
        let start = header.count + 2
        guard bytes.count > start else { return false }
        let count = Int(bytes[start - 1])
        guard tags.indices.contains(count - 1), bytes.count == start + count * 20 + 4 else { return false }
        let values = (0..<count).map { index in
            let numerator = bytes[(start + count * 12 + 4 + index * 8)...].prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            return (tag: Int(bytes[start + index * 12 + 1]), numerator: Int32(bitPattern: numerator))
        }
        return values.allSatisfy { tags.contains($0.tag) } && makerNote(values) == note
    }

    /// 애플 제조사 정보는 머리말, 항목 수, 항목(번호, 종류, 개수, 자리), 0, 분수 값 순이다. 자리는 머리말부터 센다.
    private static func makerNote(_ values: [(tag: Int, numerator: Int32)]) -> Data {
        let firstValue = header.count + 2 + values.count * 12 + 4
        var note = [UInt8](header) + bytes(values.count, 2)
        for (index, value) in values.enumerated() {
            note += bytes(value.tag, 2) + bytes(10, 2) + bytes(1, 4) + bytes(firstValue + index * 8, 4)
        }
        note += bytes(0, 4)
        for value in values { note += bytes(Int(value.numerator), 4) + bytes(Int(denominator), 4) }
        return Data(note)
    }

    private static func bytes(_ number: Int, _ count: Int) -> [UInt8] {
        (0..<count).reversed().map { UInt8(truncatingIfNeeded: number >> ($0 * 8)) }
    }
}

extension AppleHDR: Equatable {
    static func == (first: Self, second: Self) -> Bool { makerNote(first.values) == makerNote(second.values) }
}

/// 사진 파일에서 정보가 든 부분. ImageIO가 읽어 주지 않는 부분까지 파일의 구조를 따라 모두 찾는다.
struct ImageInfoBlocks {
    enum Kind {
        case exif, xmp, photoshop, other
        /// HEIC가 XMP 항목에 붙인 이름과 종류.
        case xmpType
    }

    private(set) var blocks: [(kind: Kind, range: Range<Int>)] = []
    /// 사진이 끝나는 곳. 움직이는 사진은 이 뒤에 영상이 붙어 있다.
    private(set) var end: Int

    init(_ bytes: [UInt8], type: UTType) throws {
        end = bytes.count
        switch type {
        case .jpeg: try readJPEG(bytes)
        case .heic, .heif: try readHEIF(bytes)
        case .png: try readPNG(bytes)
        default: throw ExportCopyError.unsupported
        }
    }

    /// 정보를 모두 지운다. 자리의 크기를 바꾸지 않아서 사진이 있는 위치를 적은 값이 그대로 맞는다.
    /// HDR 게인맵의 XMP는 사진을 쓰는 쪽이 다시 적을 수 없어 남긴다.
    /// `exif`를 주면 첫 EXIF 자리에 적고, 자리가 없거나 모자라면 nil을 돌려준다.
    static func erased(_ bytes: [UInt8], type: UTType, writing exif: [UInt8]? = nil) throws -> [UInt8]? {
        var copy = bytes
        let found = try ImageInfoBlocks(bytes, type: type)
        let first = found.blocks.firstIndex { $0.kind == .exif }
        if let exif {
            guard let first, exif.count <= found.blocks[first].range.count else { return nil }
        }
        for (index, (kind, range)) in found.blocks.enumerated() {
            var content: [UInt8] = []
            var filler: UInt8 = 0
            switch kind {
            case .exif:
                // 항목이 하나도 없는 EXIF.
                let empty: [UInt8] = [0x4D, 0x4D, 0, 0x2A, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0]
                content = index == first ? exif ?? empty : empty
            case .xmp:
                content = try KeptImageInfo.hdrOnly(Data(bytes[range])).map { [UInt8]($0) } ?? []
                filler = 0x20
            // 빈 포토샵 칸이 있으면 ImageIO가 거기에 머리말 없이 적는다. 쓰지 않는 칸(APP15)으로 바꾼다.
            case .photoshop: copy[range.lowerBound - 3] = 0xEF
            case .xmpType: content = xmpType
            case .other: break
            }
            // 사본을 쓰기 전이라 빈 공간과 상관없는 원본의 문제다.
            guard content.count <= range.count else { throw ExportCopyError.unsupported }
            copy.replaceSubrange(range, with: content + [UInt8](repeating: filler, count: range.count - content.count))
        }
        return Array(copy[..<found.end])
    }

    static func firstEXIF(_ bytes: [UInt8], type: UTType) throws -> [UInt8]? {
        try ImageInfoBlocks(bytes, type: type).blocks.first { $0.kind == .exif }.map { Array(bytes[$0.range]) }
    }

    /// 남기기로 한 정보만 있는지. 구조를 끝까지 읽지 못하면 던진다.
    static func hasOnlyKept(_ data: Data, type: UTType) throws -> Bool {
        if type == .tiff { return KeptImageInfo.isOnlyKept(exif: data, isTIFFFile: true) }
        let bytes = [UInt8](data)
        let found = try ImageInfoBlocks(bytes, type: type)
        return found.end == bytes.count && found.blocks.allSatisfy { kind, range in
            switch kind {
            case .exif: KeptImageInfo.isOnlyKept(exif: Data(bytes[range]))
            case .xmp: KeptImageInfo.isOnlyKept(xmp: Data(bytes[range]))
            case .photoshop: isOnlyKept(photoshop: bytes[range])
            case .xmpType: bytes[range].starts(with: xmpType) && bytes[range].dropFirst(xmpType.count).allSatisfy { $0 == 0 }
            case .other: bytes[range].allSatisfy { $0 == 0 }
            }
        }
    }

    // MARK: JPG

    /// 게인맵은 같은 파일에 이어 붙인 두 번째 JPG다. JPG가 아닌 것이 나오면 거기서 끝낸다.
    private mutating func readJPEG(_ bytes: [UInt8]) throws {
        var position = 0
        end = 0
        while true {
            let start = bytes[position...].firstIndex { $0 != 0 } ?? bytes.count
            guard start + 2 <= bytes.count, bytes[start] == 0xFF, bytes[start + 1] == 0xD8 else { break }
            position = try readJPEGImage(bytes, from: start + 2)
            end = position
        }
        guard end > 0 else { throw ExportCopyError.unsupported }
    }

    private mutating func readJPEGImage(_ bytes: [UInt8], from start: Int) throws -> Int {
        var position = start
        // 압축 데이터를 읽기 전에는 위치 표가 맞는지 알 수 없다.
        var restartTables: [Range<Int>] = []
        while position + 4 <= bytes.count || (position + 2 <= bytes.count && bytes[position + 1] == 0xD9) {
            guard bytes[position] == 0xFF else { throw ExportCopyError.unsupported }
            let marker = bytes[position + 1]
            if marker == 0xFF { position += 1; continue }
            if marker == 0xD9 {
                for table in restartTables { blocks.append((.other, table)) }
                return position + 2
            }
            let next = position + 2 + Int(bytes[position + 2]) << 8 + Int(bytes[position + 3])
            let content = position + 4
            guard next >= content, next <= bytes.count else { throw ExportCopyError.unsupported }
            func skip(_ name: String) -> Int? {
                bytes[content..<next].starts(with: name.utf8) ? content + name.utf8.count : nil
            }
            switch marker {
            case 0xC0...0xCF, 0xDB, 0xDC, 0xDD: break
            case 0xDA:
                position = Self.endOfScan(bytes, from: next)
                for table in restartTables where !Self.isRestartTable(bytes[table], in: bytes, scan: next..<position) {
                    blocks.append((.other, table))
                }
                restartTables = []
                continue
            // ImageIO가 큰 JPG에 넣는 칸. 압축 데이터의 재시작 표시(RST)가 어디 있는지 적어 여러 조각을 함께 풀게 한다.
            case 0xEA where skip("AROT\0\0") != nil: restartTables.append(content..<next)
            case 0xE0 where skip("JFIF\0") != nil && next - content == 14: break
            case 0xE2 where skip("ICC_PROFILE\0") ?? skip("MPF\0") ?? skip("urn:iso:std:iso:ts:21496:") != nil: break
            case 0xEE where skip("Adobe") != nil && next - content == 12: break
            case 0xE1:
                if let table = skip("Exif\0\0"), next - table >= 14 {
                    blocks.append((.exif, table..<next))
                } else if let xmp = skip("http://ns.adobe.com/xap/1.0/\0") {
                    blocks.append((.xmp, xmp..<next))
                } else {
                    fallthrough
                }
            case 0xED:
                blocks.append((.photoshop, content..<next))
            default: blocks.append((.other, content..<next))
            }
            position = next
        }
        throw ExportCopyError.unsupported
    }

    /// 포토샵 정보는 칸마다 "8BIM", 번호, 이름, 크기, 내용 순이다. ImageIO는 IPTC(0x0404)와 그 확인 값(0x0425)만 적는다.
    private static func isOnlyKept(photoshop content: ArraySlice<UInt8>) -> Bool {
        let bytes = Array(content)
        let header = Array("Photoshop 3.0\u{0}".utf8)
        guard bytes.starts(with: header) else { return false }
        var position = header.count
        while position < bytes.count {
            guard position + 12 <= bytes.count, bytes[position..<position + 4].elementsEqual("8BIM".utf8),
                  number(bytes, position + 6, 2) == 0 else { return false }
            let start = position + 12
            let end = start + number(bytes, position + 8, 4)
            guard end <= bytes.count else { return false }
            switch number(bytes, position + 4, 2) {
            case 0x0404 where KeptImageInfo.isOnlyKept(iptc: Data(bytes[start..<end])): break
            case 0x0425 where end - start == 16: break
            default: return false
            }
            position = end + (end - start) % 2
        }
        return true
    }

    /// "AROT", 빈칸(2), 개수(4) 뒤에 압축 데이터 안의 위치가 커지는 순서로 있고 나머지는 0인지.
    /// 위치마다 재시작 표시가 있어야 해서, 다른 글을 숨길 자리가 없다.
    private static func isRestartTable(_ table: ArraySlice<UInt8>, in bytes: [UInt8], scan: Range<Int>) -> Bool {
        let start = table.startIndex + 10
        guard table.count >= 10 else { return false }
        let count = number(bytes, start - 4, 4)
        // 일부만 고르면 어느 표시를 골랐는지로 글을 숨길 수 있어서 scan 안의 표시를 모두 적었는지 본다.
        // 압축된 픽셀 안의 FF 뒤에는 00이 붙으므로 FF D0~D7은 재시작 표시뿐이다.
        let markers = scan.dropLast().filter { bytes[$0] == 0xFF && (0xD0...0xD7).contains(bytes[$0 + 1]) }.count
        guard count == markers, count <= (table.count - 10) / 4 else { return false }
        var previous = -1
        for index in 0..<count {
            // 위치는 작은 자리부터 적는다.
            let offset = bytes[(start + index * 4)..<(start + index * 4 + 4)].reversed().reduce(0) { $0 << 8 | Int($1) }
            let marker = scan.lowerBound + offset
            guard offset > previous, marker + 1 < scan.upperBound, bytes[marker] == 0xFF, (0xD0...0xD7).contains(bytes[marker + 1])
            else { return false }
            previous = offset
        }
        return table[(start + count * 4)...].allSatisfy { $0 == 0 }
    }

    /// 압축된 픽셀이 끝나고 다음 표시가 시작하는 곳.
    private static func endOfScan(_ bytes: [UInt8], from start: Int) -> Int {
        bytes.withUnsafeBufferPointer { bytes in
            var position = start
            while position + 1 < bytes.count {
                if bytes[position] == 0xFF, bytes[position + 1] != 0, !(0xD0...0xD7).contains(bytes[position + 1]),
                   bytes[position + 1] != 0xFF { return position }
                position += 1
            }
            return bytes.count
        }
    }

    // MARK: PNG

    private mutating func readPNG(_ bytes: [UInt8]) throws {
        let pixelsAndColor: Set = [
            "IHDR", "PLTE", "IDAT", "IEND", "tRNS", "gAMA", "cHRM", "sRGB", "iCCP", "cICP", "mDCV", "cLLI", "sBIT", "bKGD", "pHYs",
        ]
        var position = 8
        var last = ""
        while last != "IEND" {
            guard position + 12 <= bytes.count else { throw ExportCopyError.unsupported }
            last = String(decoding: bytes[position + 4..<position + 8], as: UTF8.self)
            let content = position + 8
            let next = content + Self.number(bytes, position, 4)
            guard next + 4 <= bytes.count else { throw ExportCopyError.unsupported }
            let xmpHeader = Array("XML:com.adobe.xmp\0\0\0\0\0".utf8)
            if last == "eXIf" {
                blocks.append((.exif, content..<next))
            } else if last == "iTXt", bytes[content..<next].starts(with: xmpHeader) {
                blocks.append((.xmp, content + xmpHeader.count..<next))
            } else if !pixelsAndColor.contains(last) {
                blocks.append((.other, content..<next))
            }
            position = next + 4
        }
        end = position
    }

    // MARK: HEIC

    private struct Box {
        let type: String
        let content: Range<Int>
    }

    private mutating func readHEIF(_ bytes: [UInt8]) throws {
        let top = try Self.boxes(bytes, in: 0..<bytes.count)
        guard let meta = top.first(where: { $0.type == "meta" }), meta.content.count >= 4 else { throw ExportCopyError.unsupported }
        // 사진의 ftyp과 meta는 하나뿐이다. 또 있으면 뒤에 붙은 영상의 것이다.
        var seen: Set<String> = []
        for box in top where box.type != "mdat" && !(["ftyp", "meta"].contains(box.type) && seen.insert(box.type).inserted) {
            blocks.append((.other, box.content))
        }

        let children = try Self.boxes(bytes, in: meta.content.lowerBound + 4..<meta.content.upperBound)
        let structure = children.map(\.type).filter(["pitm", "iinf", "iloc", "iref", "idat", "iprp"].contains)
        // 둘이면 사진을 여는 쪽이 어느 것을 쓰는지 알 수 없다.
        guard Set(structure).count == structure.count else { throw ExportCopyError.unsupported }
        for box in children {
            switch box.type {
            case "dinf", "pitm", "iinf", "iloc", "iref", "idat", "grpl": break
            // 버전(4), 빈칸(4), 종류(4) 뒤는 빈칸과 이름이다.
            case "hdlr": blocks.append((.other, min(box.content.lowerBound + 12, box.content.upperBound)..<box.content.upperBound))
            case "iprp":
                for inner in try Self.boxes(bytes, in: box.content) where inner.type != "ipma" {
                    guard inner.type == "ipco" else { blocks.append((.other, inner.content)); continue }
                    for property in try Self.boxes(bytes, in: inner.content) where !Self.imageProperties.contains(property.type) {
                        blocks.append((.other, property.content))
                    }
                }
            default: blocks.append((.other, box.content))
            }
        }
        guard let items = children.first(where: { $0.type == "iinf" }), let places = children.first(where: { $0.type == "iloc" })
        else { throw ExportCopyError.unsupported }
        let kinds = try readItems(bytes, items)
        for box in children where box.type == "grpl" {
            for group in try Self.boxes(bytes, in: box.content) where !Self.isItemList(bytes, group.content, of: kinds) {
                blocks.append((.other, group.content))
            }
        }
        let idat = children.first { $0.type == "idat" }?.content
        let ranges = try Self.readPlaces(bytes, places.content, idat: idat?.lowerBound)
        for (id, kind) in kinds.sorted(by: { $0.key < $1.key }) {
            guard let kind else { continue }
            let parts = ranges[id] ?? []
            for (index, range) in parts.enumerated() {
                guard kind == .exif else {
                    // 여러 조각으로 나뉜 XMP는 한 조각만 읽을 수 없어 남기지 않는다.
                    blocks.append((parts.count == 1 ? kind : .other, range))
                    continue
                }
                // EXIF 앞의 네 바이트는 표까지의 거리다.
                guard index == 0, parts.count == 1, range.count >= 4 else { throw ExportCopyError.unsupported }
                let table = range.lowerBound + 4 + Self.number(bytes, range.lowerBound, 4)
                guard table + 14 <= range.upperBound else { throw ExportCopyError.unsupported }
                blocks.append((.exif, table..<range.upperBound))
                let prefix = range.lowerBound + 4..<table
                if !bytes[prefix].elementsEqual("Exif\0\0".utf8) { blocks.append((.other, prefix)) }
            }
        }
        try readUnused(in: top.filter { $0.type == "mdat" }.map(\.content) + (idat.map { [$0] } ?? []), items: kinds, ranges)
    }

    /// 항목이 가리키지 않는 바이트. 파일 뒤에 붙은 영상이나 지워진 정보가 여기에 있다.
    private mutating func readUnused(in areas: [Range<Int>], items: [Int: Kind?], _ ranges: [Int: [Range<Int>]]) throws {
        let used = items.keys.flatMap { ranges[$0] ?? [] }.sorted { $0.lowerBound < $1.lowerBound }
        // 상자를 걸치거나 다른 상자에 있는 항목은 어디까지 사진인지 알 수 없다.
        guard used.allSatisfy({ range in areas.contains { $0.lowerBound <= range.lowerBound && range.upperBound <= $0.upperBound } })
        else { throw ExportCopyError.unsupported }
        // 지울 정보가 사진과 겹치면 사진까지 지워진다.
        let pictures = items.filter { $0.value == nil }.flatMap { ranges[$0.key] ?? [] }
        guard !blocks.contains(where: { block in pictures.contains { $0.overlaps(block.range) } }) else { throw ExportCopyError.unsupported }
        for area in areas {
            var position = area.lowerBound
            for range in used where area.contains(range.lowerBound) {
                if range.lowerBound > position { blocks.append((.other, position..<range.lowerBound)) }
                position = max(position, range.upperBound)
            }
            if position < area.upperBound { blocks.append((.other, position..<area.upperBound)) }
        }
    }

    /// 버전(4), 묶음 번호(4), 개수(4) 뒤에 이 파일에 있는 항목의 번호만 있는지. HDR 사진은 밝은 사진과 보통 사진을 이렇게 묶는다.
    private static func isItemList(_ bytes: [UInt8], _ content: Range<Int>, of items: [Int: Kind?]) -> Bool {
        guard content.count >= 12 else { return false }
        let count = number(bytes, content.lowerBound + 8, 4)
        return content.count == 12 + count * 4
            && (0..<count).allSatisfy { items.keys.contains(number(bytes, content.lowerBound + 12 + $0 * 4, 4)) }
    }

    /// 빈 이름과 XMP라는 종류. 이름만 0으로 지우면 종류 앞에 빈칸이 늘어, ImageIO가 XMP를 찾지 못한다.
    private static let xmpType = Array("\0application/rdf+xml".utf8)

    /// 크기, 색, 방향, 압축 설정, HDR 밝기처럼 그리는 데 쓰는 속성.
    private static let imageProperties: Set = [
        "hvcC", "lhvC", "av1C", "avcC", "ispe", "pixi", "colr", "pasp", "irot", "imir", "clap", "auxC", "clli", "mdcv", "cclv", "amve",
        "a1op", "a1lx", "lsel", "rloc",
    ]

    /// 사진이 아닌 항목의 번호와 종류. 사진이면 nil이다.
    private mutating func readItems(_ bytes: [UInt8], _ box: Box) throws -> [Int: Kind?] {
        guard let version = bytes[box.content].first else { throw ExportCopyError.unsupported }
        let headerSize = version == 0 ? 6 : 8
        guard box.content.count >= headerSize else { throw ExportCopyError.unsupported }
        var kinds: [Int: Kind?] = [:]
        for item in try Self.boxes(bytes, in: box.content.lowerBound + headerSize..<box.content.upperBound) {
            // 버전과 표시(4), 번호(2나 4), 보호(2), 종류(4).
            guard item.type == "infe", let version = bytes[item.content].first, item.content.count >= (version == 3 ? 14 : 12)
            else { throw ExportCopyError.unsupported }
            let idSize: Int
            switch version {
            case 2: idSize = 2
            case 3: idSize = 4
            default: throw ExportCopyError.unsupported
            }
            let type = item.content.lowerBound + 4 + idSize + 2
            let texts = bytes[min(type + 4, item.content.upperBound)..<item.content.upperBound]
            let name = String(decoding: bytes[type..<type + 4], as: UTF8.self)
            // 이름, 종류, 그 밖의 글이 0으로 나뉘어 있다. 이름은 대개 비어 있고, 아무 글이나 적을 수 있다.
            let parts = texts.split(separator: 0, maxSplits: 2, omittingEmptySubsequences: false)
            let isXMP = name == "mime" && parts.count > 1 && parts[1].elementsEqual(Self.xmpType.dropFirst())
            blocks.append((isXMP ? .xmpType : .other, texts.startIndex..<texts.endIndex))
            let id = Self.number(bytes, item.content.lowerBound + 4, idSize)
            guard !kinds.keys.contains(id) else { throw ExportCopyError.unsupported }
            switch name {
            case "hvc1", "av01", "avc1", "jpeg", "grid", "iden", "iovl", "tmap": kinds[id] = .some(nil)
            case "Exif": kinds[id] = .exif
            case "mime": kinds[id] = isXMP ? .xmp : .other
            default: kinds[id] = .other
            }
        }
        return kinds
    }

    /// 항목마다 내용이 파일의 어디에 있는지.
    private static func readPlaces(_ bytes: [UInt8], _ box: Range<Int>, idat: Int?) throws -> [Int: [Range<Int>]] {
        var position = box.lowerBound
        func read(_ size: Int) throws -> Int {
            guard position + size <= box.upperBound else { throw ExportCopyError.unsupported }
            defer { position += size }
            return number(bytes, position, size)
        }
        let version = try read(4) >> 24
        guard version <= 2 else { throw ExportCopyError.unsupported }
        let sizes = try read(2)
        let (offsetSize, lengthSize, baseSize, indexSize) = (sizes >> 12, sizes >> 8 & 15, sizes >> 4 & 15, version == 0 ? 0 : sizes & 15)
        guard [offsetSize, lengthSize, baseSize, indexSize].allSatisfy([0, 4, 8].contains) else { throw ExportCopyError.unsupported }
        var places: [Int: [Range<Int>]] = [:]
        for _ in 0..<(try read(version < 2 ? 2 : 4)) {
            let id = try read(version < 2 ? 2 : 4)
            let method = version == 0 ? 0 : try read(2) & 15
            // 0이 아니면 내용이 다른 파일에 있다.
            guard try read(2) == 0 else { throw ExportCopyError.unsupported }
            var start = try read(baseSize)
            guard start <= bytes.count else { throw ExportCopyError.unsupported }
            switch method {
            case 0: break
            case 1:
                guard let idat else { throw ExportCopyError.unsupported }
                start += idat
            default: throw ExportCopyError.unsupported
            }
            for _ in 0..<(try read(2)) {
                _ = try read(indexSize)
                let offset = try read(offsetSize)
                let length = try read(lengthSize)
                // 8바이트로 적은 큰 값은 더하기만 해도 앱이 꺼진다. 하나씩 파일 크기와 비교한 뒤 더한다.
                // 길이 0은 "파일 끝까지"라는 뜻일 수 있어, 비어 있다고 보지 않는다.
                guard offset <= bytes.count, 1...bytes.count ~= length, start + offset + length <= bytes.count
                else { throw ExportCopyError.unsupported }
                places[id, default: []].append(start + offset..<start + offset + length)
            }
        }
        return places
    }

    private static func boxes(_ bytes: [UInt8], in range: Range<Int>) throws -> [Box] {
        var boxes: [Box] = []
        var position = range.lowerBound
        while position < range.upperBound {
            guard position + 8 <= range.upperBound else { throw ExportCopyError.unsupported }
            var size = number(bytes, position, 4)
            var header = 8
            if size == 0 { size = range.upperBound - position }
            if size == 1, position + 16 <= range.upperBound {
                size = number(bytes, position + 8, 8)
                header = 16
            }
            guard size >= header, size <= range.upperBound - position else { throw ExportCopyError.unsupported }
            boxes.append(Box(
                type: String(decoding: bytes[position + 4..<position + 8], as: UTF8.self), content: position + header..<position + size
            ))
            position += size
        }
        return boxes
    }

    /// 8바이트까지 읽는다. `Int`보다 큰 값은 `Int.max`로 준다.
    private static func number(_ bytes: [UInt8], _ start: Int, _ size: Int) -> Int {
        Int(clamping: bytes[start..<start + size].reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
    }
}

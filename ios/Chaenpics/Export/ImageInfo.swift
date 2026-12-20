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
    private static let hdr: Set = [
        "http://ns.apple.com/HDRGainMap/1.0/", "http://ns.adobe.com/hdr-gain-map/1.0/", "http://ns.apple.com/pixeldatainfo/1.0/",
    ]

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
    /// TIFF에서 픽셀과 색을 읽는 데 필요한 번호. 0x02BC는 XMP, 0x83BB는 IPTC라 내용을 따로 본다.
    private static let tiffTags: Set<Int> = exifTags.union([
        0x00FE, 0x0100, 0x0101, 0x0102, 0x0103, 0x0106, 0x010A, 0x0111, 0x0115, 0x0116, 0x0117, 0x011C, 0x013D, 0x013E, 0x013F,
        0x0140, 0x0142, 0x0143, 0x0144, 0x0145, 0x0152, 0x0153, 0x02BC, 0x83BB, 0x8773,
    ])

    /// 원본에서 남길 정보만 새로 적은 것.
    static func filtered(_ metadata: CGImageMetadata?) throws -> CGMutableImageMetadata {
        let kept = CGImageMetadataCreateMutable()
        for tag in tags(of: metadata) where isKept(tag) {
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

    /// HDR 게인맵의 정보만 남긴 XMP. 남길 것이 없으면 nil이다.
    static func hdrOnly(_ xmp: Data) throws -> Data? {
        let metadata = CGImageMetadataCreateFromXMPData(xmp as CFData)
        let all = tags(of: metadata)
        let kept = all.filter { hdr.contains(namespace(of: $0)) }
        if kept.isEmpty { return nil }
        if kept.count == all.count { return xmp }
        let copy = CGImageMetadataCreateMutable()
        for tag in kept {
            guard let prefix = CGImageMetadataTagCopyPrefix(tag), let name = CGImageMetadataTagCopyName(tag) else { continue }
            CGImageMetadataRegisterNamespaceForPrefix(copy, namespace(of: tag) as CFString, prefix, nil)
            CGImageMetadataSetTagWithPath(copy, nil, "\(prefix):\(name)" as CFString, tag)
        }
        guard let data = CGImageMetadataCreateXMPData(copy, nil) else { throw ExportCopyError.notApplied }
        return data as Data
    }

    static func isOnlyKept(xmp: Data) -> Bool {
        if xmp.allSatisfy({ $0 == 0 || $0 == 0x20 }) { return true }
        // 읽지 못하는 XMP에는 무엇이 있는지 모른다.
        guard let metadata = CGImageMetadataCreateFromXMPData(xmp as CFData) else { return false }
        return tags(of: metadata).allSatisfy(isKept)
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
        func isKept(table start: Int, isRoot: Bool) -> Bool {
            guard let count = number(start, 2), number(start + 2 + count * 12, 4) == 0 else { return false }
            return (0..<count).allSatisfy { index in
                let entry = start + 2 + index * 12
                guard let tag = number(entry, 2), let length = number(entry + 4, 4), let value = number(entry + 8, 4),
                      (isTIFFFile && isRoot ? tiffTags : exifTags).contains(tag) else { return false }
                switch tag {
                case 0x8769: return isRoot && isKept(table: value, isRoot: false)
                case 0x02BC: return value + length <= bytes.count && isOnlyKept(xmp: bytes.subdata(in: value..<value + length))
                case 0x83BB: return value + length <= bytes.count && isOnlyKept(iptc: bytes.subdata(in: value..<value + length))
                default: return true
                }
            }
        }
        return number(4, 4).map { isKept(table: $0, isRoot: true) } ?? false
    }

    private static func isKept(_ tag: CGImageMetadataTag) -> Bool {
        let namespace = namespace(of: tag)
        return hdr.contains(namespace) || names[namespace]?.contains(CGImageMetadataTagCopyName(tag) as String? ?? "") == true
    }

    private static func namespace(of tag: CGImageMetadataTag) -> String { CGImageMetadataTagCopyNamespace(tag) as String? ?? "" }

    /// `iio`는 ImageIO가 읽으면서 붙이는 표시라 파일에는 없다.
    private static func tags(of metadata: CGImageMetadata?) -> [CGImageMetadataTag] {
        (metadata.flatMap(CGImageMetadataCopyTags) as? [CGImageMetadataTag] ?? [])
            .filter { CGImageMetadataTagCopyPrefix($0) as String? != "iio" }
    }
}

/// 사진 파일에서 정보가 든 부분. ImageIO가 읽어 주지 않는 부분까지 파일의 구조를 따라 모두 찾는다.
struct ImageInfoBlocks {
    enum Kind { case exif, xmp, photoshop, other }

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
    static func erased(_ bytes: [UInt8], type: UTType) throws -> [UInt8] {
        var copy = bytes
        let found = try ImageInfoBlocks(bytes, type: type)
        for (kind, range) in found.blocks {
            var content: [UInt8] = []
            var filler: UInt8 = 0
            switch kind {
            // 항목이 하나도 없는 EXIF.
            case .exif: content = [0x4D, 0x4D, 0, 0x2A, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0]
            case .xmp:
                content = try KeptImageInfo.hdrOnly(Data(bytes[range])).map { [UInt8]($0) } ?? []
                filler = 0x20
            // 빈 포토샵 칸이 있으면 ImageIO가 거기에 머리말 없이 적는다. 쓰지 않는 칸(APP15)으로 바꾼다.
            case .photoshop: copy[range.lowerBound - 3] = 0xEF
            case .other: break
            }
            guard content.count <= range.count else { throw ExportCopyError.notApplied }
            copy.replaceSubrange(range, with: content + [UInt8](repeating: filler, count: range.count - content.count))
        }
        return Array(copy[..<found.end])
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
        while position + 4 <= bytes.count || (position + 2 <= bytes.count && bytes[position + 1] == 0xD9) {
            guard bytes[position] == 0xFF else { throw ExportCopyError.unsupported }
            let marker = bytes[position + 1]
            if marker == 0xFF { position += 1; continue }
            if marker == 0xD9 { return position + 2 }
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
                continue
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
        for box in top where !["ftyp", "meta", "mdat"].contains(box.type) { blocks.append((.other, box.content)) }

        let children = try Self.boxes(bytes, in: meta.content.lowerBound + 4..<meta.content.upperBound)
        for box in children {
            switch box.type {
            case "hdlr", "dinf", "pitm", "iinf", "iloc", "iref", "idat", "grpl": break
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
        let idat = children.first { $0.type == "idat" }?.content.lowerBound
        let ranges = try Self.readPlaces(bytes, places.content, idat: idat)
        for (id, kind) in kinds {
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
            }
        }
    }

    /// 크기, 색, 방향, 압축 설정, HDR 밝기처럼 그리는 데 쓰는 속성.
    private static let imageProperties: Set = [
        "hvcC", "lhvC", "av1C", "avcC", "ispe", "pixi", "colr", "pasp", "irot", "imir", "clap", "auxC", "clli", "mdcv", "cclv", "amve",
        "a1op", "a1lx", "lsel", "rloc", "free",
    ]

    /// 사진이 아닌 항목의 번호와 종류. 사진이면 nil이다.
    private mutating func readItems(_ bytes: [UInt8], _ box: Box) throws -> [Int: Kind?] {
        let countSize = bytes[box.content.lowerBound] == 0 ? 2 : 4
        var kinds: [Int: Kind?] = [:]
        for item in try Self.boxes(bytes, in: box.content.lowerBound + 4 + countSize..<box.content.upperBound) {
            guard item.type == "infe", item.content.count >= 12 else { throw ExportCopyError.unsupported }
            let idSize: Int
            switch bytes[item.content.lowerBound] {
            case 2: idSize = 2
            case 3: idSize = 4
            default: throw ExportCopyError.unsupported
            }
            let type = item.content.lowerBound + 4 + idSize + 2
            let texts = bytes[min(type + 4, item.content.upperBound)..<item.content.upperBound]
            // 항목에 붙인 이름. 아무 글이나 적을 수 있다.
            if let nameEnd = texts.firstIndex(of: 0), nameEnd > texts.startIndex { blocks.append((.other, texts.startIndex..<nameEnd)) }
            let id = Self.number(bytes, item.content.lowerBound + 4, idSize)
            switch String(decoding: bytes[type..<type + 4], as: UTF8.self) {
            case "hvc1", "av01", "avc1", "jpeg", "grid", "iden", "iovl", "tmap": kinds[id] = .some(nil)
            case "Exif": kinds[id] = .exif
            case "mime": kinds[id] = texts.split(separator: 0).first.map { String(decoding: $0, as: UTF8.self) } == "application/rdf+xml" ? .xmp : .other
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
        var places: [Int: [Range<Int>]] = [:]
        for _ in 0..<(try read(version < 2 ? 2 : 4)) {
            let id = try read(version < 2 ? 2 : 4)
            let method = version == 0 ? 0 : try read(2) & 15
            _ = try read(2)
            let base = try read(baseSize)
            var start = base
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
                guard start + offset + length <= bytes.count else { throw ExportCopyError.unsupported }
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

    private static func number(_ bytes: [UInt8], _ start: Int, _ size: Int) -> Int {
        Int(truncatingIfNeeded: bytes[start..<start + size].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } & UInt64(Int.max >> 1))
    }
}

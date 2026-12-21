import AVFoundation
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Chaenpics

/// 시험 파일에 넣는 위치. 실제로 간 곳이 아니라 이 시험에서만 찾는 값이다.
enum SecretPlace {
    static let latitude = "33.46123"
    static let longitude = "126.31123"
    static let city = "SECRETCITY"

    /// 글자 방식이 달라도 찾는다. 앱의 판정을 쓰지 않고 바이트를 그대로 본다. `loci`는 MP4가 좌표를 숫자로 적는 상자다.
    static func isFound(in data: Data) -> Bool {
        [latitude, longitude, city, "33:27:36", "33,27.6N", "+33.46", "126.31", "loci"].contains { text in
            [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian].contains { data.range(of: text.data(using: $0)!) != nil }
        }
    }

    static let geo = "<geo:lat>\(latitude)</geo:lat><geo:long>\(longitude)</geo:long>"
    static let gps = "<exif:GPSLatitude>33,27.6N</exif:GPSLatitude><exif:GPSLongitude>126,18.6E</exif:GPSLongitude>"

    static func xmp(_ body: String) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" xmlns:exif="http://ns.adobe.com/exif/1.0/" \
        xmlns:geo="http://www.w3.org/2003/01/geo/wgs84_pos#" xmlns:xmpNote="http://ns.adobe.com/xmp/note/">\(body)</rdf:Description>\
        </rdf:RDF></x:xmpmeta>
        """
    }
}

/// 위치를 사진 파일의 여러 자리에 넣는다. 카메라와 편집 앱마다 쓰는 자리와 이름이 다르다.
enum HiddenPhotoPlace: String, CaseIterable, Sendable {
    case geoXMP, geoXMPWithEXIF, cityXMP, utf16XMP, extendedXMP, placeNameIPTC, makerNote, comment, unknownSegment, secondEXIF

    var jpeg: Data {
        let header = Data("http://ns.adobe.com/xap/1.0/\0".utf8)
        func xmp(_ body: String) -> Data { segment(0xE1, header + Data(SecretPlace.xmp(body).utf8)) }
        return switch self {
        case .geoXMP: plainJPEG(with: xmp(SecretPlace.geo))
        case .geoXMPWithEXIF: plainJPEG(with: exif(maker: "none") + xmp(SecretPlace.geo))
        case .cityXMP: plainJPEG(with: xmp("<photoshop:City>\(SecretPlace.city)</photoshop:City>"))
        case .utf16XMP: plainJPEG(with: segment(0xE1, header + SecretPlace.xmp(SecretPlace.gps).data(using: .utf16)!))
        case .extendedXMP: {
            let body = Data(SecretPlace.xmp(SecretPlace.gps).utf8)
            let id = String(repeating: "A", count: 32)
            return plainJPEG(with: xmp("<xmpNote:HasExtendedXMP>\(id)</xmpNote:HasExtendedXMP>")
                + segment(0xE1, joined(Data("http://ns.adobe.com/xmp/extension/\0\(id)".utf8), body.count.bytes(4), 0.bytes(4), body)))
        }()
        // 2:27은 도시(2:90)와 다른 "내용이 가리키는 곳의 이름"이다.
        case .placeNameIPTC: {
            let record = Data([0x1C, 2, 27]) + SecretPlace.city.utf8.count.bytes(2) + Data(SecretPlace.city.utf8)
            let padded = record + Data(count: record.count % 2)
            return plainJPEG(with: segment(0xED, joined(
                Data("Photoshop 3.0\08BIM".utf8), 0x0404.bytes(2), 0.bytes(2), padded.count.bytes(4), padded
            )))
        }()
        case .makerNote: plainJPEG(with: exif(maker: SecretPlace.city))
        case .comment: plainJPEG(with: segment(0xFE, Data(SecretPlace.latitude.utf8)))
        case .unknownSegment: plainJPEG(with: segment(0xEB, Data("place\0\(SecretPlace.city)".utf8)))
        case .secondEXIF: plainJPEG(with: exif(maker: "none") + exif(maker: SecretPlace.city))
        }
    }

    /// 촬영 정보와 제조사 정보(0x927C)만 있는 EXIF.
    private func exif(maker: String) -> Data {
        let note = Data(maker.utf8) + Data(count: 4)
        func table(_ tag: Int, type: Int, count: Int, value: Int) -> Data {
            joined(1.bytes(2), tag.bytes(2), type.bytes(2), count.bytes(4), value.bytes(4), 0.bytes(4))
        }
        return segment(0xE1, joined(
            Data("Exif\0\0MM".utf8), 42.bytes(2), 8.bytes(4),
            table(0x8769, type: 4, count: 1, value: 26), table(0x927C, type: 7, count: note.count, value: 44), note
        ))
    }

    private func segment(_ marker: UInt8, _ body: Data) -> Data { Data([0xFF, marker]) + (body.count + 2).bytes(2) + body }

    /// 정보를 모두 걷어 낸 JPG 앞에 `segments`를 붙인다.
    private func plainJPEG(with segments: Data) -> Data {
        let jpeg = [UInt8](imageData(.jpeg, hasLocation: false))
        var (position, rest) = (2, Data())
        while jpeg[position + 1] != 0xDA {
            let end = position + 2 + Int(jpeg[position + 2]) << 8 + Int(jpeg[position + 3])
            if !(0xE0...0xEF).contains(jpeg[position + 1]) { rest += jpeg[position..<end] }
            position = end
        }
        return Data([0xFF, 0xD8]) + segments + rest + jpeg[position...]
    }
}

/// `tEXt` 조각에 장소를 적은 PNG. ImageIO는 이 조각을 위치로 알려 주지 않는다.
func pngWithPlaceText() -> Data {
    let body = Data("tEXtLocation\0\(SecretPlace.city)".utf8)
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in body {
        crc ^= UInt32(byte)
        for _ in 0..<8 { crc = crc & 1 == 1 ? crc >> 1 ^ 0xEDB8_8320 : crc >> 1 }
    }
    var png = imageData(.png, hasLocation: false)
    // 서명 8바이트와 IHDR 25바이트 뒤.
    png.insert(contentsOf: (body.count - 4).bytes(4) + body + Int(~crc).bytes(4), at: 33)
    return png
}

/// 그림이 여러 장 든 파일.
func multiImageData(_ type: UTType) -> Data {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 2, nil)!
    for height in [240, 200] {
        let source = CGImageSourceCreateWithData(imageData(.png, height: height, hasLocation: false) as CFData, nil)!
        CGImageDestinationAddImage(destination, CGImageSourceCreateImageAtIndex(source, 0, nil)!, nil)
    }
    precondition(CGImageDestinationFinalize(destination))
    return data as Data
}

/// 밝기를 올리는 지도(게인맵)가 붙은 사진. 얼마나 밝힐지는 아이폰처럼 애플 제조사 정보 33번과 48번에 적고, 17번에는 지명을 넣는다.
func hdrImageData(_ type: UTType, hasOtherInfo: Bool = true) -> Data {
    let source = CGImageSourceCreateWithData(imageData(type, hasLocation: hasOtherInfo) as CFData, nil)!
    let metadata = CGImageMetadataCreateMutable()
    CGImageMetadataRegisterNamespaceForPrefix(metadata, "http://ns.apple.com/HDRGainMap/1.0/" as CFString, "HDRGainMap" as CFString, nil)
    CGImageMetadataSetValueWithPath(metadata, nil, "HDRGainMap:HDRGainMapVersion" as CFString, "65536" as CFString)
    let gainMap: [CFString: Any] = [
        kCGImageAuxiliaryDataInfoData: Data((0..<160 * 120).map { UInt8($0 % 251) }),
        kCGImageAuxiliaryDataInfoDataDescription: [
            "PixelFormat": kCVPixelFormatType_OneComponent8, "Width": 160, "Height": 120, "BytesPerRow": 160,
        ],
        kCGImageAuxiliaryDataInfoMetadata: metadata,
    ]
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    var maker: [String: Any] = ["33": 1.0, "48": 0.0]
    if hasOtherInfo { maker["17"] = SecretPlace.city }
    CGImageDestinationAddImageFromSource(destination, source, 0, [kCGImagePropertyMakerAppleDictionary: maker] as CFDictionary)
    CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeHDRGainMap, gainMap as CFDictionary)
    precondition(CGImageDestinationFinalize(destination))
    return data as Data
}

/// 게인맵의 밝기 값. 줄 끝을 채우는 바이트는 읽을 때마다 달라서 뺀다.
func gainMap(of data: Data) -> [Data]? {
    let source = CGImageSourceCreateWithData(data as CFData, nil)!
    let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) as? [CFString: Any]
    guard let bytes = info?[kCGImageAuxiliaryDataInfoData] as? Data,
          let shape = info?[kCGImageAuxiliaryDataInfoDataDescription] as? [String: Any],
          let width = shape["Width"] as? Int, let height = shape["Height"] as? Int, let rowSize = shape["BytesPerRow"] as? Int
    else { return nil }
    return (0..<height).map { bytes.subdata(in: $0 * rowSize..<$0 * rowSize + width) }
}

/// EXIF 항목 하나만 든 HEIC의 뼈대. 크기를 적는 값만 바꿔 깨진 파일을 만든다.
struct HEIFSkeleton: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var base = 0
    var offset = 8
    var length = 18
    var itemList: Data?
    var property = Data(count: 4)

    var bytes: [UInt8] {
        let item = box("infe", joined(Data([2, 0, 0, 0]), 1.bytes(2), 0.bytes(2), Data("Exif\0".utf8)))
        let items = box("iinf", itemList ?? joined(Data(count: 4), 1.bytes(2), item))
        let places = box("iloc", joined(
            Data([1, 0, 0, 0]), 0x8880.bytes(2), 1.bytes(2), 1.bytes(2), 0.bytes(2), 0.bytes(2), base.bytes(8),
            1.bytes(2), offset.bytes(8), length.bytes(8)
        ))
        let properties = box("iprp", box("ipco", box("free", property)))
        // `mdat`의 내용 18바이트를 EXIF로 가리킨다. 앞의 4바이트는 표까지의 거리이고 여기서는 0이다.
        return [UInt8](joined(box("mdat", Data(count: 24)), box("meta", joined(Data(count: 4), items, places, properties))))
    }

    static let damaged = [
        HEIFSkeleton(testDescription: "모두 2^62-1", base: Int.max >> 1, offset: Int.max >> 1, length: Int.max >> 1),
        HEIFSkeleton(testDescription: "시작", base: Int.max), HEIFSkeleton(testDescription: "거리", offset: Int.max),
        HEIFSkeleton(testDescription: "길이", length: Int.max), HEIFSkeleton(testDescription: "음수로 읽히는 값", base: -1),
        HEIFSkeleton(testDescription: "길이 0", length: 0), HEIFSkeleton(testDescription: "파일보다 긴 길이", length: 4_000),
        HEIFSkeleton(testDescription: "빈 항목 목록", itemList: Data()), HEIFSkeleton(testDescription: "짧은 항목 목록", itemList: Data(count: 5)),
        HEIFSkeleton(testDescription: "짧은 항목", itemList: joined(Data(count: 4), 1.bytes(2), box("infe", Data([3]) + Data(count: 11)))),
        HEIFSkeleton(testDescription: "빈 항목", itemList: joined(Data(count: 4), 1.bytes(2), box("infe", Data()))),
    ]
}

/// 사진 항목이 가리키지 않는 곳에 위치를 더한다.
enum UnusedHEIFBytes: String, CaseIterable, Sendable {
    /// HEIC 뒤에 통째로 붙은 영상.
    case movie
    case secondMdat
    /// 사진과 같은 `mdat`의 끝.
    case endOfMdat

    func added(to photo: Data) async throws -> Data {
        let place = Data("\(SecretPlace.city) \(SecretPlace.latitude)".utf8)
        switch self {
        case .movie: return photo + (try await HiddenVideoPlace.subtitle.movie())
        case .secondMdat: return photo + box("mdat", place)
        case .endOfMdat:
            let mdat = topBoxes(photo).last!
            precondition(mdat.type == "mdat" && mdat.range.upperBound == photo.count)
            let content = photo[mdat.range].dropFirst(mdat.headerSize)
            // 앞의 크기를 적는 방식을 그대로 두어야 사진의 위치가 밀리지 않는다.
            let size = mdat.range.count + place.count
            let header = mdat.headerSize == 16 ? joined(1.bytes(4), Data("mdat".utf8), size.bytes(8)) : size.bytes(4) + Data("mdat".utf8)
            return joined(photo[..<mdat.range.lowerBound], header, content, place)
        }
    }
}

private func topBoxes(_ data: Data, in range: Range<Int>? = nil) -> [(type: String, range: Range<Int>, headerSize: Int)] {
    func number(_ start: Int, _ count: Int) -> Int { data[start..<start + count].reduce(0) { $0 << 8 | Int($1) } }
    var (boxes, position, end) = ([(type: String, range: Range<Int>, headerSize: Int)](), range?.lowerBound ?? 0, range?.upperBound ?? data.count)
    while position < end {
        let isLong = number(position, 4) == 1
        let size = isLong ? number(position + 8, 8) : number(position, 4)
        boxes.append((String(decoding: data[position + 4..<position + 8], as: UTF8.self), position..<position + size, isLong ? 16 : 8))
        position += size
    }
    return boxes
}

/// XMP 항목마다 이름으로 지명을 붙인다. 길어진 `meta`는 파일 끝에 새로 적어서 사진의 위치가 밀리지 않는다.
func heicWithNamedXMP(_ photo: Data) -> Data {
    let meta = topBoxes(photo).first { $0.type == "meta" }!
    let children = topBoxes(photo, in: meta.range.lowerBound + 12..<meta.range.upperBound).map { child -> Data in
        guard child.type == "iinf" else { return photo[child.range] }
        let items = topBoxes(photo, in: child.range.lowerBound + 14..<child.range.upperBound).map { item -> Data in
            var content = Data(photo[item.range].dropFirst(8))
            if let type = content.range(of: Data("\0application/rdf+xml".utf8)) {
                content.insert(contentsOf: Data(SecretPlace.city.utf8), at: type.lowerBound)
            }
            return box("infe", content)
        }
        return box("iinf", photo[child.range].dropFirst(8).prefix(6) + items.reduce(Data(), +))
    }
    var copy = photo
    copy.replaceSubrange(meta.range.lowerBound + 4..<meta.range.lowerBound + 8, with: Data("free".utf8))
    return copy + box("meta", Data(count: 4) + children.reduce(Data(), +))
}

func gainMapTags(of data: Data) -> [String] {
    let source = CGImageSourceCreateWithData(data as CFData, nil)!
    let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) as? [CFString: Any]
    guard let metadata = info?[kCGImageAuxiliaryDataInfoMetadata] else { return [] }
    let tags = CGImageMetadataCopyTags(metadata as! CGImageMetadata) as? [CGImageMetadataTag] ?? []
    return tags.compactMap { CGImageMetadataTagCopyName($0) as String? }
}

/// 항목의 종류와 조각의 위치를 마음대로 적은 HEIC의 뼈대. `mdat`의 내용은 파일의 8번째부터 47번째 바이트이고 모두 0이 아니다.
struct HEIFItems: Sendable, CustomTestStringConvertible {
    struct Item: Sendable {
        var type = "hvc1"
        var text = Data([0])
        var isInMeta = false
        var source = 0
        /// 시작과 길이.
        var parts: [[Int]] = []
    }

    let testDescription: String
    var items: [Item]
    /// 남아야 하는 바이트의 파일 안 위치.
    var kept: Set<Int> = []
    var handlerName = ""
    var extra = Data()

    let mdat = 8..<48

    var bytes: [UInt8] {
        let list = items.enumerated().map { index, item in
            box("infe", joined(Data([2, 0, 0, 0]), (index + 1).bytes(2), 0.bytes(2), Data(item.type.utf8), item.text))
        }
        let places = items.enumerated().map { index, item in
            joined((index + 1).bytes(2), (item.isInMeta ? 1 : 0).bytes(2), item.source.bytes(2), item.parts.count.bytes(2))
                + item.parts.map { $0[0].bytes(4) + $0[1].bytes(4) }.reduce(Data(), +)
        }
        let handler = joined(Data(count: 8), Data("pict".utf8), Data(count: 12), Data("\(handlerName)\0".utf8))
        return [UInt8](joined(
            box("mdat", Data(1...40)),
            box("meta", joined(
                Data(count: 4), box("hdlr", handler),
                box("iinf", joined(Data(count: 4), items.count.bytes(2), list.reduce(Data(), +))),
                box("iloc", joined(Data([1, 0, 0, 0]), 0x4400.bytes(2), items.count.bytes(2), places.reduce(Data(), +))), extra
            ))
        ))
    }

    static let readable = [
        HEIFItems(testDescription: "여러 조각", items: [Item(parts: [[30, 5], [10, 8]])], kept: Set(30..<35).union(10..<18)),
        HEIFItems(testDescription: "겹친 사진", items: [Item(parts: [[10, 20]]), Item(parts: [[20, 15]]), Item(parts: [[12, 3]])], kept: Set(10..<35)),
        HEIFItems(testDescription: "같은 조각을 쓰는 사진", items: [Item(parts: [[8, 16]]), Item(parts: [[8, 16]])], kept: Set(8..<24)),
        HEIFItems(testDescription: "글은 지우고 사진은 남김", items: [Item(parts: [[8, 8]]), Item(type: "mime", parts: [[16, 8]])], kept: Set(8..<16)),
        HEIFItems(testDescription: "내용이 없는 사진", items: [Item(type: "iden"), Item(parts: [[40, 8]])], kept: Set(40..<48)),
        HEIFItems(
            testDescription: "idat에 있는 사진", items: [Item(type: "grid", isInMeta: true, parts: [[0, 4]]), Item(parts: [[8, 39]])],
            kept: Set(8..<47), extra: box("idat", Data([0, 0, 1, 1, 9, 9]))
        ),
    ]

    static let unclear = [
        HEIFItems(testDescription: "길이 0은 끝까지일 수 있다", items: [Item(parts: [[8, 0]])]),
        HEIFItems(testDescription: "mdat보다 긴 사진", items: [Item(parts: [[8, 41]])]),
        HEIFItems(testDescription: "mdat보다 먼저 시작하는 사진", items: [Item(parts: [[7, 8]])]),
        HEIFItems(testDescription: "다른 상자에 있는 사진", items: [Item(parts: [[60, 4]])]),
        HEIFItems(testDescription: "다른 파일에 있는 사진", items: [Item(source: 1, parts: [[8, 8]])]),
        HEIFItems(testDescription: "글과 겹친 사진", items: [Item(parts: [[8, 20]]), Item(type: "mime", parts: [[20, 10]])]),
        HEIFItems(testDescription: "둘인 iloc", items: [Item(parts: [[8, 8]])], extra: box("iloc", Data([1, 0, 0, 0, 0x44, 0, 0, 0]))),
    ]

    static let withText: [HEIFItems] = {
        let (place, photo) = (Data(SecretPlace.city.utf8), Item(parts: [[8, 40]]))
        func texts(_ parts: String...) -> Data { Data(parts.map { $0 + "\0" }.joined().utf8) }
        func group(_ content: Data) -> Data { box("grpl", box("altr", content)) }
        return [
            HEIFItems(testDescription: "사진의 이름", items: [Item(text: texts(SecretPlace.city), parts: [[8, 40]])]),
            HEIFItems(testDescription: "XMP의 이름", items: [photo, Item(type: "mime", text: texts(SecretPlace.city, "application/rdf+xml"))]),
            HEIFItems(testDescription: "XMP 종류 뒤", items: [photo, Item(type: "mime", text: texts("", "application/rdf+xml", "", SecretPlace.city))]),
            HEIFItems(testDescription: "다른 글의 종류", items: [photo, Item(type: "mime", text: texts("application/rdf+xml", SecretPlace.city))]),
            HEIFItems(testDescription: "hdlr의 이름", items: [photo], handlerName: SecretPlace.city),
            HEIFItems(testDescription: "묶음의 뒤", items: [photo], extra: group(joined(Data(count: 4), 9.bytes(4), 1.bytes(4), 1.bytes(4), place))),
            HEIFItems(testDescription: "묶음의 항목 번호", items: [photo], extra: group(joined(Data(count: 4), 9.bytes(4), 3.bytes(4), place, Data(count: 2)))),
        ]
    }()
}

/// 위치를 동영상의 여러 자리에 넣는다.
enum HiddenVideoPlace: String, CaseIterable, Sendable {
    /// 드론처럼 자막에 좌표를 적는다.
    case subtitle
    /// 시간별 정보 트랙. 이름만으로는 위치인지 알 수 없다.
    case timedMetadata
    /// 소니 카메라처럼 파일 끝의 XML에 적는다.
    case cameraXML
    case xmpBox
    case placeName

    func movie() async throws -> Data {
        switch self {
        case .subtitle: return try await videoData(.mov, extra: .subtitle("[latitude: \(SecretPlace.latitude)] [longitude: \(SecretPlace.longitude)]"))
        case .timedMetadata: return try await videoData(.mov, extra: .timedMetadata("\(SecretPlace.latitude) \(SecretPlace.longitude)"))
        case .cameraXML:
            let xml = #"<NonRealTimeMeta><Group name="ExifGPS"><Item name="Latitude" value="33:27:36.123"/></Group></NonRealTimeMeta>"#
            let handler = box("hdlr", Data(count: 8) + Data("nrtm".utf8) + Data(count: 13))
            return try await videoData(.mp4, hasLocation: false) + box("meta", Data(count: 4) + handler + box("xml ", Data(count: 4) + Data(xml.utf8)))
        case .xmpBox:
            let id: [UInt8] = [0xBE, 0x7A, 0xCF, 0xCB, 0x97, 0xA9, 0x42, 0xE8, 0x9C, 0x71, 0x99, 0x94, 0x91, 0xE3, 0xAF, 0xAC]
            return try await videoData(.mp4, hasLocation: false) + box("uuid", Data(id) + Data(SecretPlace.xmp(SecretPlace.geo).utf8))
        case .placeName: return try await videoData(.mov, extra: .placeName(SecretPlace.city))
        }
    }

    var fileExtension: String { [.cameraXML, .xmpBox].contains(self) ? "mp4" : "mov" }
}

/// `videoData`가 화면 옆에 함께 넣는 것.
enum ExtraTrack {
    case sound
    case subtitle(String)
    case timedMetadata(String)
    case placeName(String)

    private static let duration = CMTimeRange(start: .zero, duration: CMTime(value: 5, timescale: 30))
    private static let timedIdentifier = "mdta/com.example.camera-state"

    /// 쓰기를 시작하기 전에 트랙을 더하고, 시작한 뒤 내용을 넣는 일을 돌려준다.
    func add(to writer: AVAssetWriter) throws -> () throws -> Void {
        switch self {
        case .placeName: return {}
        case .sound:
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
            ])
            writer.add(input)
            return {
                let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44_100, channels: 1, interleaved: true)!
                let bytes = Data((0..<7_350).flatMap { [UInt8($0 % 100), UInt8($0 % 20)] })
                input.append(try sample(bytes, format.formatDescription, count: 7_350, each: CMTime(value: 1, timescale: 44_100), size: 2))
                input.markAsFinished()
            }
        case .subtitle(let text):
            let font = joined(18.bytes(4), Data("ftab".utf8), 1.bytes(2), 1.bytes(2), Data([5]), Data("Serif".utf8))
            let style = joined(Data(count: 4), 1.bytes(2), Data([0, 18, 255, 255, 255, 255]))
            let content = joined(Data("tx3g".utf8), Data(count: 6), 1.bytes(2), Data(count: 4), Data([1, 0xFF]), Data(count: 12), style, font)
            let description = (content.count + 4).bytes(4) + content
            var format: CMFormatDescription?
            let status = description.withUnsafeBytes {
                CMTextFormatDescriptionCreateFromBigEndianTextDescriptionData(
                    allocator: nil, bigEndianTextDescriptionData: $0.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    size: description.count, flavor: nil, mediaType: kCMMediaType_Subtitle, formatDescriptionOut: &format
                )
            }
            guard status == noErr, let format else { throw CocoaError(.featureUnsupported) }
            let input = AVAssetWriterInput(mediaType: .subtitle, outputSettings: nil, sourceFormatHint: format)
            writer.add(input)
            return {
                let bytes = text.utf8.count.bytes(2) + Data(text.utf8)
                input.append(try sample(bytes, format, count: 1, each: Self.duration.duration, size: bytes.count))
                input.markAsFinished()
            }
        case .timedMetadata(let text):
            var format: CMFormatDescription?
            CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
                allocator: nil, metadataType: kCMMetadataFormatType_Boxed,
                metadataSpecifications: [[
                    kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier: Self.timedIdentifier,
                    kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType: kCMMetadataBaseDataType_UTF8,
                ]] as CFArray, formatDescriptionOut: &format
            )
            let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: format)
            let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
            writer.add(input)
            return {
                let item = AVMutableMetadataItem()
                item.identifier = AVMetadataIdentifier(Self.timedIdentifier)
                item.dataType = kCMMetadataBaseDataType_UTF8 as String
                item.value = text as NSString
                adaptor.append(AVTimedMetadataGroup(items: [item], timeRange: Self.duration))
                input.markAsFinished()
            }
        }
    }

    private func sample(_ data: Data, _ format: CMFormatDescription, count: Int, each: CMTime, size: Int) throws -> CMSampleBuffer {
        let block = try CMBlockBuffer(length: data.count)
        try data.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
        return try CMSampleBuffer(
            dataBuffer: block, formatDescription: format, numSamples: count,
            sampleTimings: [CMSampleTimingInfo(duration: each, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)], sampleSizes: [size]
        )
    }
}

private func box(_ type: String, _ content: Data) -> Data { (content.count + 8).bytes(4) + Data(type.utf8) + content }

private func joined(_ parts: Data...) -> Data { parts.reduce(Data(), +) }

private extension Int {
    /// 큰 자리부터 적은 바이트.
    func bytes(_ count: Int) -> Data { Data((0..<count).reversed().map { UInt8(truncatingIfNeeded: self >> ($0 * 8)) }) }
}

/// 사진 XMP에 HDR 이름공간의 태그를 넣는다. 아이폰은 숫자 하나씩만 쓰지만, 구조나 목록 안에는 무엇이든 넣을 수 있다.
enum HDRXMP: CaseIterable {
    case numbers, gainMapType, child, qualifier, list, childWithOtherRoot, madeUpName, textInKnownName, textInGainMapType

    static let gainMapURN = "urn:com:apple:photo:2020:aux:hdrgainmap"
    /// 위치를 넣지 않은 모양.
    var hasPlace: Bool { ![.numbers, .gainMapType].contains(self) }

    private var body: String {
        let version = "<HDRGainMap:HDRGainMapVersion>65536</HDRGainMap:HDRGainMapVersion>"
        let child = #"<HDRGainMap:Extra rdf:parseType="Resource">\#(SecretPlace.gps)</HDRGainMap:Extra>"#
        return switch self {
        case .numbers: version + "<HDRGainMap:HDRGainMapHeadroom>2.5</HDRGainMap:HDRGainMapHeadroom>"
        case .child: version + child
        case .qualifier:
            version + #"<HDRGainMap:HDRGainMapHeadroom rdf:parseType="Resource"><rdf:value>2.5</rdf:value>\#(SecretPlace.gps)</HDRGainMap:HDRGainMapHeadroom>"#
        case .list: version + "<hdrgm:GainMapMax><rdf:Seq><rdf:li>\(SecretPlace.city)</rdf:li></rdf:Seq></hdrgm:GainMapMax>"
        case .childWithOtherRoot: "<dc:format>image/jpeg</dc:format>" + version + child
        case .madeUpName:
            version + "<HDRGainMap:Place>\(SecretPlace.city) \(SecretPlace.latitude)</HDRGainMap:Place><hdrgm:Place>\(SecretPlace.city)</hdrgm:Place>"
        case .textInKnownName:
            version + "<HDRGainMap:HDRGainMapHeadroom>\(SecretPlace.latitude),\(SecretPlace.longitude)</HDRGainMap:HDRGainMapHeadroom>"
                + "<hdrgm:Version>\(SecretPlace.city)</hdrgm:Version><hdrgm:BaseRenditionIsHDR>\(SecretPlace.city)</hdrgm:BaseRenditionIsHDR>"
        // 게인맵 표시는 정해진 값이어야 남는다. 같은 글자(소문자, 숫자, :)로 좌표와 도시를 적을 수 있다.
        case .gainMapType: version + "<apdi:AuxiliaryImageType>\(Self.gainMapURN)</apdi:AuxiliaryImageType>"
        case .textInGainMapType:
            version + "<apdi:AuxiliaryImageType>urn:com:apple:photo:33:27:36:\(SecretPlace.city.lowercased())</apdi:AuxiliaryImageType>"
        }
    }

    var xmp: String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:HDRGainMap="http://ns.apple.com/HDRGainMap/1.0/" \
        xmlns:hdrgm="http://ns.adobe.com/hdr-gain-map/1.0/" xmlns:exif="http://ns.adobe.com/exif/1.0/" \
        xmlns:apdi="http://ns.apple.com/pixeldatainfo/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/">\(body)</rdf:Description></rdf:RDF></x:xmpmeta>
        """
    }

    /// `rawJPEG`는 XMP를 바이트 그대로 넣고, 나머지는 ImageIO가 다시 적는다.
    enum File: CaseIterable {
        case heic, jpeg, rawJPEG
        var fileExtension: String { self == .heic ? "heic" : "jpg" }
    }

    func image(_ file: File) -> Data {
        if file == .rawJPEG { return Self.jpeg(withXMP: xmp, hasLocation: false) }
        let type: UTType = file == .heic ? .heic : .jpeg
        let source = CGImageSourceCreateWithData(imageData(type, width: 640, height: 480, hasLocation: false) as CFData, nil)!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        let metadata = CGImageMetadataCreateFromXMPData(Data(xmp.utf8) as CFData)!
        CGImageDestinationAddImageAndMetadata(destination, CGImageSourceCreateImageAtIndex(source, 0, nil)!, metadata, nil)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// XMP를 바이트 그대로 JPG의 맨 앞 APP1에 넣는다.
    static func jpeg(withXMP xmp: String, hasLocation: Bool) -> Data {
        var bytes = [UInt8](imageData(.jpeg, width: 640, height: 480, hasLocation: hasLocation))
        let payload = Array("http://ns.adobe.com/xap/1.0/\0".utf8) + Array(xmp.utf8)
        bytes.insert(contentsOf: [0xFF, 0xE1, UInt8((payload.count + 2) >> 8), UInt8((payload.count + 2) & 0xFF)] + payload, at: 2)
        return Data(bytes)
    }

    /// 사진 XMP에서 HDR 태그 중 값이 글 하나인 것.
    static func values(of data: Data) -> [String: String] {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        let tags = CGImageSourceCopyMetadataAtIndex(source, 0, nil).flatMap(CGImageMetadataCopyTags) as? [CGImageMetadataTag] ?? []
        return tags.reduce(into: [:]) { values, tag in
            guard CGImageMetadataTagCopyPrefix(tag) as String? == "HDRGainMap", let name = CGImageMetadataTagCopyName(tag) as String?,
                  let value = CGImageMetadataTagCopyValue(tag) else { return }
            values[name] = "\(value)"
        }
    }
}

/// HDR 값만 든 XMP를 한 줄로 짧게 적은 것. 안드로이드 Ultra HDR은 hdrgm을 속성 형식으로 적는다.
enum ShortHDRXMP: CaseIterable {
    case appleElements, adobeAttributes

    var xmp: String {
        let head = #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">"#
        return switch self {
        case .appleElements:
            head + #"<rdf:Description rdf:about="" xmlns:HDRGainMap="http://ns.apple.com/HDRGainMap/1.0/">"#
                + "<HDRGainMap:HDRGainMapVersion>65536</HDRGainMap:HDRGainMapVersion>"
                + "<HDRGainMap:HDRGainMapHeadroom>2.5</HDRGainMap:HDRGainMapHeadroom></rdf:Description></rdf:RDF></x:xmpmeta>"
        case .adobeAttributes:
            head + #"<rdf:Description rdf:about="" xmlns:hdrgm="http://ns.adobe.com/hdr-gain-map/1.0/" "#
                + #"hdrgm:Version="1.0" hdrgm:GainMapMin="0" hdrgm:GainMapMax="2.3" hdrgm:Gamma="1" hdrgm:OffsetSDR="0.015625" "#
                + #"hdrgm:OffsetHDR="0.015625" hdrgm:HDRCapacityMin="0" hdrgm:HDRCapacityMax="2.3" hdrgm:BaseRenditionIsHDR="False"/>"#
                + "</rdf:RDF></x:xmpmeta>"
        }
    }

    var values: [String: String] {
        switch self {
        case .appleElements: ["HDRGainMap:HDRGainMapVersion": "65536", "HDRGainMap:HDRGainMapHeadroom": "2.5"]
        case .adobeAttributes: [
            "hdrgm:Version": "1.0", "hdrgm:GainMapMin": "0", "hdrgm:GainMapMax": "2.3", "hdrgm:Gamma": "1", "hdrgm:OffsetSDR": "0.015625",
            "hdrgm:OffsetHDR": "0.015625", "hdrgm:HDRCapacityMin": "0", "hdrgm:HDRCapacityMax": "2.3", "hdrgm:BaseRenditionIsHDR": "False",
        ]
        }
    }

    /// 사본 XMP의 태그를 "접두사:이름"으로 읽는다.
    static func values(of data: Data) -> [String: String] {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        let tags = CGImageSourceCopyMetadataAtIndex(source, 0, nil).flatMap(CGImageMetadataCopyTags) as? [CGImageMetadataTag] ?? []
        return tags.reduce(into: [:]) { values, tag in
            guard let prefix = CGImageMetadataTagCopyPrefix(tag) as String?, prefix != "iio",
                  let name = CGImageMetadataTagCopyName(tag) as String?, let value = CGImageMetadataTagCopyValue(tag) else { return }
            values["\(prefix):\(name)"] = "\(value)"
        }
    }
}

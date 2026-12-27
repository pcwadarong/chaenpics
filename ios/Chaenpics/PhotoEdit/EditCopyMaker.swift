import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum EditCopyError: Error, Equatable {
    /// 바탕 사진이 휴지통에 들어갔거나 완전히 지워졌다.
    case baseGone
    /// 받은 원본의 해시가 사진 정보와 다르다.
    case originalDamaged
    /// 원본을 풀거나 새 파일을 쓰지 못했다.
    case notRendered
}

/// "새 사진으로 저장"의 새 원본을 만든다(docs/PHOTO_EDIT.md 5절). 원본을 받아 `PhotoEdit.applied(to:pixels:)`로 원본 해상도 그대로 그리고,
/// 썸네일과 해시를 만들어 업로드 큐에 넣을 사본을 돌려준다. 받은 원본은 그린 뒤 지우고, R2와 바탕 사진은 건드리지 않는다.
enum EditCopyMaker {
    /// 원본 화질 내보내기의 편집한 모습과 같은 값이다(docs/PHOTO_EDIT.md 3절).
    static let quality = 0.95

    /// `parent/{saveId}` 폴더에 파일을 만든다. 실패하면 그 폴더를 지운다. 큐에 넣는 것은 부르는 쪽이 한다.
    /// `base`는 저장하기 직전에 다시 읽은 바탕 사진이다. 폴더, 날짜, 장소 같은 값을 여기서 옮겨 적는다.
    static func make(
        base: Photo, edit: PhotoEdit, tagIds: [Tag.ID], saveId: String, originals: any OriginalFiles, in parent: URL
    ) async throws -> (folder: URL, copy: EditCopy) {
        let folder = parent.appending(path: saveId, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let type = outputType(of: base)
            let source = folder.appending(path: "base")
            try await originals.copyOriginal(of: base, to: source)
            guard try FileDigest.sha256(of: source) == base.sha256.lowercased() else { throw EditCopyError.originalDamaged }
            let original = folder.appending(path: "original.\(type.preferredFilenameExtension ?? "jpg")")
            let pixels = try await Task.detached(priority: .userInitiated) {
                try render(source, edit: edit, to: original, type: type)
            }.value
            try FileManager.default.removeItem(at: source)
            let thumbnails = try await Thumbnails.make(from: original, isVideo: false, in: folder)
            guard let small = thumbnails[.small], let large = thumbnails[.large] else { throw EditCopyError.notRendered }
            let digests = try FileDigest.digests(of: original)
            let bytes = try original.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let photo = newPhoto(
                base: base, saveId: saveId, type: type, digests: digests, bytes: bytes,
                width: Int(pixels.width), height: Int(pixels.height)
            )
            let copy = EditCopy(
                id: saveId, basePhotoId: base.id, folder: saveId, original: original.lastPathComponent,
                thumbSmall: small.lastPathComponent, thumbLarge: large.lastPathComponent, photo: photo,
                tagBatches: EditCopy.batches(of: tagIds), state: .prepared
            )
            return (folder, copy)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// 원본이 HEIC면 HEIC, 아니면 JPG다(PNG, TIFF도 JPG). 원본 화질 내보내기의 편집한 모습과 같다.
    static func outputType(of base: Photo) -> UTType {
        guard let type = UTType(mimeType: base.mime), type.conforms(to: .heic) || type.conforms(to: .heif) else { return .jpeg }
        return .heic
    }

    /// 원본 해상도로 그린다. 화질을 낮추지 않는다. 4,800만 화소 원본이면 풀린 원본과 그린 그림이 각각 약 192MB(8비트 RGBA)이고,
    /// Core Image의 중간 버퍼(16비트면 약 384MB)와 인코더 몫까지 더해 최고 0.5~0.9GB로 추정한다. 실기기에서 재지 않았다.
    /// iPhone 16 Pro(8GB)에서 앱이 쓸 수 있는 양 안으로 본다. 확대처럼 4096px로 줄이지 않는 이유는, 새 사진이
    /// 바탕 사진을 대신할 원본이 될 수 있어서다. HDR 게인맵은 옮기지 않아 새 사진은 보통 밝기다(조각 5에서 내보내기와 같이 다룬다).
    static func render(_ source: URL, edit: PhotoEdit, to output: URL, type: UTType) throws -> CGSize {
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
              let image = CIImage(contentsOf: source, options: [.applyOrientationProperty: true]),
              !image.extent.isEmpty
        else { throw EditCopyError.notRendered }
        let pixels = edit.outputPixels(of: image.extent.size)
        let drawn = autoreleasepool { PhotoEdit.render(edit.applied(to: image, pixels: pixels), colorSpace: edit.outputColorSpace(image.colorSpace)) }
        guard let drawn, let destination = CGImageDestinationCreateWithURL(output as CFURL, type.identifier as CFString, 1, nil)
        else { throw EditCopyError.notRendered }
        CGImageDestinationAddImage(destination, drawn, metadata(properties, pixels: pixels) as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw EditCopyError.notRendered }
        return pixels
    }

    /// 원본의 EXIF, GPS, TIFF, IPTC를 옮긴다. 그림을 이미 돌려 그렸으니 방향은 1(그대로)이고, EXIF의 크기는 그린 크기다.
    /// 제조사 칸(HDR 밝기 값 등)은 그린 그림과 맞지 않아 옮기지 않는다.
    static func metadata(_ properties: [CFString: Any], pixels: CGSize) -> [CFString: Any] {
        var metadata: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality, kCGImagePropertyOrientation: 1]
        for key in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] { metadata[key] = properties[key] }
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            metadata[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = Int(pixels.width)
            exif[kCGImagePropertyExifPixelYDimension] = Int(pixels.height)
            metadata[kCGImagePropertyExifDictionary] = exif
        }
        return metadata
    }

    /// 새 사진의 기록 값. 폴더, 찍은 시각(바꾼 값 포함), 시차, 위치, 장소 이름, 필름 정보는 바탕 사진과 같고,
    /// 메모, 링크, 즐겨찾기는 옮기지 않는다. 사진 앱의 사진이 아니라 `source_asset_id`가 비고, 라이브 포토도 사진 한 장이다.
    static func newPhoto(
        base: Photo, saveId: String, type: UTType, digests: FileDigest.Digests, bytes: Int, width: Int, height: Int
    ) -> NewPhoto {
        let baseExt = (base.fileName as NSString).pathExtension
        let stem = (base.fileName as NSString).deletingPathExtension
        let fileName: String
        if let baseType = UTType(filenameExtension: baseExt), baseType.conforms(to: type) {
            // 형식이 같으면 바탕의 확장자를 그대로 쓴다. JPEG의 기본 확장자는 "jpeg"라 "IMG_4021.JPG"가 ".JPEG"로 바뀌지 않게 한다.
            fileName = base.fileName
        } else {
            let ext = type.preferredFilenameExtension ?? "jpg"
            // 사진 앱의 이름처럼 확장자가 대문자였으면 대문자로 둔다. "IMG_4021.HEIC"
            fileName = "\(stem).\(!baseExt.isEmpty && baseExt == baseExt.uppercased() ? ext.uppercased() : ext)"
        }
        var photo = NewPhoto(
            sha256: digests.sha256, md5: digests.md5, fileName: fileName, mime: type.preferredMIMEType ?? "image/jpeg",
            bytes: bytes, width: width, height: height, durationMs: nil, kind: .photo,
            takenAtOriginal: base.takenAtOriginal, tzOffset: base.tzOffset, lat: base.lat, lng: base.lng, sourceAssetId: nil
        )
        photo.folderId = base.folderId
        photo.source = .photoLibrary
        photo.filmStock = base.filmStock
        photo.rollNo = base.rollNo
        photo.takenAtOverride = base.takenAtOverride
        photo.locationOverride = base.locationOverride
        photo.placeName = base.placeName
        photo.placeDetail = base.placeDetail
        photo.editedFromId = base.id
        photo.editSaveId = saveId
        return photo
    }
}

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
            // 원본 해상도로 그린다. 새 사진이 바탕 사진을 대신할 원본이 될 수 있어 확대처럼 4096px로 줄이지 않는다.
            // 색 보정이 없으면 HDR 게인맵에도 같은 기하를 입혀 남긴다(4-4).
            let written = try await Task.detached(priority: .userInitiated) {
                try EditedImageFile.write(source, edit: edit, to: original, type: type)
            }.value
            let pixels = written.pixels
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
                tagBatches: EditCopy.batches(of: tagIds), hdr: written.hdr, state: .prepared
            )
            return (folder, copy)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// 원본이 HEIC면 HEIC, 아니면 JPG다(PNG, TIFF도 JPG). 원본 화질 내보내기의 편집한 모습과 같다.
    static func outputType(of base: Photo) -> UTType { EditedImageFile.type(of: base) }

    /// 새 사진의 기록 값. 폴더, 찍은 시각(바꾼 값 포함), 시차, 위치, 장소 이름, 필름 정보는 바탕 사진과 같고,
    /// 메모, 링크, 즐겨찾기는 옮기지 않는다. 사진 앱의 사진이 아니라 `source_asset_id`가 비고, 라이브 포토도 사진 한 장이다.
    /// 동영상(`VideoEditCopyMaker`)은 만든 파일의 길이와 바탕의 종류(동영상, 화면 녹화)를 넘긴다.
    static func newPhoto(
        base: Photo, saveId: String, type: UTType, digests: FileDigest.Digests, bytes: Int, width: Int, height: Int,
        durationMs: Int? = nil, kind: Photo.Kind = .photo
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
            bytes: bytes, width: width, height: height, durationMs: durationMs, kind: kind,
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

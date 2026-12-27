import Foundation
import UIKit
import UniformTypeIdentifiers

/// 사진 한 장을 다른 앱에 붙여 넣는 "사진 복사". 클립보드에는 그림 바이트 하나만 넣는다.
/// 저장소 주소, 파일 이름, 사진 id는 넣지 않고, 위치와 제조사 칸, XMP는 그림에서도 뺀다(소유자 지시 2026-12-27).
enum PhotoClipboard {
    /// 붙여 넣는 앱이 모두 읽는 형식. HEIC만 두면 읽지 못하는 앱이 있고, PNG는 4,800만 화소면 100MB를 넘는다.
    static let type = UTType.jpeg

    enum Failure: Error, Equatable {
        /// 시트를 연 뒤 휴지통으로 갔거나 지워졌다.
        case gone
        case originalUnavailable
        /// 받은 파일의 SHA-256이 저장할 때와 다르다.
        case originalDamaged
        /// 그리거나 정보를 빼지 못했다. 원본이나 썸네일로 바꿔 넣지 않는다.
        case notMade
    }

    /// 복사할 사진. 한 장이고 동영상과 RAW가 아닐 때만 있다. RAW와 JPEG 묶음은 표지(JPEG)다.
    static func target(of photos: [Photo]) -> Photo? {
        let kept = photos.withoutBundledRaws
        guard kept.count == 1, let photo = kept.first, !photo.isVideoFile, !photo.isRaw else { return nil }
        return photo
    }

    /// 화면에 보이는 모습의 JPG를 만든다. 편집한 사진은 편집한 모습이고, 라이브 포토는 사진만이다.
    /// 편집이 없어도 같은 길(`EditedImageFile.write`)로 다시 그린다. 게인맵은 남기지 않는다. 밝기 값이 제조사 칸에 들어가서다.
    /// 그린 뒤 내보내기의 위치 빼기(`ImageCopy.rewrite`)를 그대로 거쳐 `KeptImageInfo`(찍은 날, 노출, 카메라)만 남긴다.
    /// 메인 스레드에서 부르지 않는다. 그리는 동안 원본 크기의 픽셀을 든다.
    nonisolated static func make(_ photo: Photo, originals: any OriginalFiles, in workspace: URL) async throws -> Data {
        let work = workspace.appending(path: "copy-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let original = work.appending(path: "original")
        try await orFail(.originalUnavailable) { try await originals.copyOriginal(of: photo, to: original) }
        guard try orFail(.originalUnavailable, { try FileDigest.sha256(of: original) }) == photo.sha256.lowercased()
        else { throw Failure.originalDamaged }
        try Task.checkCancellation()

        let drawn = work.appending(path: "drawn.jpg")
        try orFail(.notMade) {
            _ = try autoreleasepool {
                try EditedImageFile.write(original, edit: photo.exportedEdit ?? PhotoEdit(), to: drawn, type: type, keepsHDR: false)
            }
        }
        try? FileManager.default.removeItem(at: original)
        try Task.checkCancellation()

        let copy = work.appending(path: "copy.jpg")
        try orFail(.notMade) {
            _ = try autoreleasepool { try ImageCopy.rewrite(drawn, to: copy, date: nil, removesLocation: true) }
        }
        return try orFail(.notMade) { try Data(contentsOf: copy) }
    }

    /// 취소와 저장 공간 부족은 그대로 던지고, 나머지는 `failure`로 바꾼다.
    private static func orFail<Value>(_ failure: Failure, _ work: () async throws -> Value) async throws -> Value {
        do { return try await work() } catch { throw converted(error, failure) }
    }

    private static func orFail<Value>(_ failure: Failure, _ work: () throws -> Value) throws -> Value {
        do { return try work() } catch { throw converted(error, failure) }
    }

    private static func converted(_ error: any Error, _ failure: Failure) -> any Error {
        // 취소하면 URLSession은 URLError를 던진다.
        if Task.isCancelled { return CancellationError() }
        return error.isOutOfSpace ? error : failure
    }

    /// 클립보드의 항목을 그림 하나로 바꾼다. 앞서 복사한 글이나 다른 형식은 남기지 않는다.
    @MainActor
    static func put(_ jpeg: Data, on pasteboard: UIPasteboard) {
        pasteboard.setItems([[type.identifier: jpeg]])
    }
}

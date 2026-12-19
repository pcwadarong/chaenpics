import UIKit

/// 화면이 사진 데이터를 읽는 유일한 통로. 목데이터인지 서버인지 화면은 모른다.
/// 정렬은 화면마다 달라서 목록의 순서는 약속하지 않는다.
protocol PhotoRepository: Sendable {
    func folders() async throws -> [Folder]
    /// 이 폴더에 바로 들어 있는 사진만 준다. 하위 폴더의 사진과 휴지통에 있는 사진은 뺀다.
    func photos(in folderId: Folder.ID) async throws -> [Photo]
    /// 휴지통에 있는 사진도 준다. `thumbnail(for:size:)`도 같다.
    func photo(id: Photo.ID) async throws -> Photo
    func thumbnail(for photoId: Photo.ID, size: ThumbnailSize) async throws -> UIImage
}

enum ThumbnailSize: Sendable {
    case small, large

    /// 긴 변의 픽셀 수.
    var maxEdge: Int {
        switch self {
        case .small: 512
        case .large: 1600
        }
    }
}

/// 빈 폴더와 없는 폴더를 화면이 구분할 수 있게, 없는 id는 빈 값 대신 에러로 알린다.
enum PhotoRepositoryError: Error, Equatable {
    case folderNotFound(Folder.ID)
    case photoNotFound(Photo.ID)
}

import Foundation
import Photos

/// 사진 앱의 사진을 지우는 유일한 길. 읽기(`PhotoLibrarySource`)와 나눠 둬서, 업로드 큐처럼 읽기만 하는 쪽은 지울 수 없다.
/// 부르는 곳은 `DeleteFromLibraryForm` 하나다. 그 폼이 서버에 원본이 있는지 방금 확인한 사진만 넘긴다.
protocol PhotoLibraryEraser: Sendable {
    /// iOS가 시스템 확인창을 띄워 사용자에게 한 번 더 묻는다. 지운 사진은 사진 앱의 최근 삭제된 항목으로 간다.
    func erase(_ ids: [LibraryAsset.ID]) async -> LibraryErasure
}

/// 사진 앱에 지우기를 요청한 결과. 장 수는 요청 앞뒤로 사진 앱에 있는지 다시 읽어서 센다.
struct LibraryErasure: Hashable, Sendable {
    enum Answer: Hashable, Sendable {
        /// 사진 앱이 요청을 받아들였다.
        case accepted
        /// 시스템 확인창에서 사용자가 지우지 않기를 골랐다.
        case declined
        /// 사진 앱이 오류로 답했다.
        case failed
    }

    let answer: Answer
    /// 요청 앞뒤 사이에 사진 앱에서 사라진 수. 받아들였다는 답만 보고 다 지웠다고 믿지 않는다.
    let erased: Int
    /// 요청 뒤에도 사진 앱에 남아 있는 수.
    let remaining: Int
}

/// 실제 사진 앱. 지우기는 사진 앱의 트랜잭션 하나로 보내 iOS가 장 수를 담아 한 번만 묻는다.
struct PhotoKitEraser: PhotoLibraryEraser {
    func erase(_ ids: [LibraryAsset.ID]) async -> LibraryErasure {
        let found = Self.fetch(ids)
        let before = found.count
        let answer: LibraryErasure.Answer
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(found)
            }
            answer = .accepted
        } catch let error as PHPhotosError where error.code == .userCancelled {
            answer = .declined
        } catch {
            answer = .failed
        }
        let after = Self.fetch(ids).count
        return LibraryErasure(answer: answer, erased: max(before - after, 0), remaining: after)
    }

    /// `PhotoKitLibrary`와 같이 내 보관함의 사진만. 공유 앨범의 사진은 이 앱이 가져오지 않았다.
    private static func fetch(_ ids: [LibraryAsset.ID]) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.includeAssetSourceTypes = [.typeUserLibrary]
        return PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options)
    }
}

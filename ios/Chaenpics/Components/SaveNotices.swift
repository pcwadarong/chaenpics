import SwiftUI

/// 사진의 즐겨찾기와 태그를 저장하지 못했을 때 탭 아래에 나오는 알림.
struct SaveNotices: View {
    let editor: PhotoEditor

    var body: some View {
        // 저장이 실패하기 전에 사진 정보를 떠났을 수 있어 어느 화면에서든 보이게 한다.
        if !editor.failedFavoriteIds.isEmpty {
            SaveNotice(
                message: "즐겨찾기 \(editor.failedFavoriteIds.count.photoCountText)을 저장하지 못했어요",
                buttonTitle: "다시 저장",
                action: editor.retryFavorites
            )
        }
        if !editor.purgingFavoriteIds.isEmpty {
            SaveNotice(
                message: "완전히 지우는 중인 사진이라 즐겨찾기를 바꿀 수 없어요",
                buttonTitle: "닫기",
                action: editor.dismissPurgingNotice
            )
        }
        if !editor.purgedFavoriteIds.isEmpty {
            SaveNotice(
                message: "완전히 지운 사진 \(editor.purgedFavoriteIds.count.photoCountText)의 즐겨찾기는 저장하지 않았어요",
                buttonTitle: "닫기",
                action: editor.dismissPurgedFavoriteNotice
            )
        }
        if !editor.failedTagPhotoIds.isEmpty {
            SaveNotice(
                message: "사진 \(editor.failedTagPhotoIds.count.photoCountText)의 태그를 저장하지 못했어요",
                buttonTitle: "다시 저장",
                action: editor.retryTags
            )
        }
        if !editor.purgingTagPhotoIds.isEmpty {
            SaveNotice(
                message: "완전히 지우는 중인 사진이라 태그를 바꿀 수 없어요",
                buttonTitle: "닫기",
                action: editor.dismissPurgingTagNotice
            )
        }
        if !editor.purgedTagPhotoIds.isEmpty {
            SaveNotice(
                message: "완전히 지운 사진 \(editor.purgedTagPhotoIds.count.photoCountText)의 태그는 저장하지 않았어요",
                buttonTitle: "닫기",
                action: editor.dismissPurgedTagNotice
            )
        }
        if !editor.missingTagPhotoIds.isEmpty {
            SaveNotice(
                message: "고른 태그가 없어져서 사진 \(editor.missingTagPhotoIds.count.photoCountText)에 저장하지 않았어요",
                buttonTitle: "닫기",
                action: editor.dismissMissingTagNotice
            )
        }
    }
}

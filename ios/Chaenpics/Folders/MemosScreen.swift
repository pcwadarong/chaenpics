import SwiftUI

struct MemosScreen: View {
    let repository: any PhotoRepository

    @State private var loader: Loader<[PhotoMemo]>

    init(repository: any PhotoRepository) {
        self.repository = repository
        _loader = State(initialValue: Loader {
            async let photos = repository.allPhotos()
            async let memos = repository.memos()
            return try await PhotoMemo.newestFirst(photos: photos, memos: memos)
        })
    }

    var body: some View {
        SubScreen(title: "메모", meta: loader.value.map { Set($0.map(\.photo.id)).count.photoCountText }) {
            LoadableView(loader: loader, failureMessage: "메모를 불러오지 못했어요") { photoMemos in
                if photoMemos.isEmpty {
                    MessageText("메모를 남긴 사진이 없어요")
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(photoMemos) { row($0) }
                    }
                    .padding(.horizontal, Theme.Spacing.screenMargin)
                }
            }
        }
    }

    private func row(_ photoMemo: PhotoMemo) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ThumbnailView(photoId: photoMemo.photo.id, repository: repository)
                .frame(width: 88)
                .frame(minHeight: 88)
            Theme.Colors.ink.frame(width: Theme.Shape.outline)
            VStack(alignment: .leading, spacing: 4) {
                Text(photoMemo.photo.dayAndPlace)
                    .font(Theme.Fonts.meta(11))
                    .foregroundStyle(Theme.Colors.pencil)
                Text(photoMemo.memo.body)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .outlined()
        .accessibilityElement(children: .combine)
    }
}

struct PhotoMemo: Identifiable, Sendable {
    let photo: Photo
    let memo: Memo

    var id: Memo.ID { memo.id }

    /// 사진에 남긴 메모. 날짜에 남긴 메모는 날짜별 보기에서 읽는다. 최근에 쓴 순서다.
    static func newestFirst(photos: [Photo], memos: [Memo]) -> [PhotoMemo] {
        let photosById = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        return memos
            .filter { $0.targetKind == .photo }
            .compactMap { memo in photosById[memo.targetId].map { PhotoMemo(photo: $0, memo: memo) } }
            .sorted { ($0.memo.updatedAt, $0.id) > ($1.memo.updatedAt, $1.id) }
    }
}

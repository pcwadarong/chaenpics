import SwiftUI

struct MemosScreen: View {
    let repository: any PhotoRepository
    let open: (FolderRoute) -> Void

    @State private var loader: Loader<PhotoMemos>

    init(repository: any PhotoRepository, editor: PhotoEditor, open: @escaping (FolderRoute) -> Void) {
        self.repository = repository
        self.open = open
        _loader = State(initialValue: Loader(editor: editor) {
            async let photos = repository.allPhotos()
            async let memos = repository.memos()
            return try await PhotoMemos(photos: photos, memos: memos)
        })
    }

    var body: some View {
        SubScreen(title: "메모", meta: loader.value?.photoIds.count.photoCountText) {
            LoadableView(loader: loader, failureMessage: "메모를 불러오지 못했어요") { photoMemos in
                if photoMemos.list.isEmpty {
                    MessageText("메모를 남긴 사진이 없어요")
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(photoMemos.list) { photoMemo in
                            Button {
                                open(.photo(photoMemo.photo.id, in: photoMemos.photoIds, from: "메모"))
                            } label: {
                                row(photoMemo)
                            }
                            .buttonStyle(.plain)
                        }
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
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .outlined()
        .contentShape(.rect)
    }
}

struct PhotoMemos: Sendable, PhotoEditable {
    /// 지운 메모를 되돌리면 목록에서 빠졌던 사진이 다시 들어와서 모든 사진을 들고 있는다.
    private var photos: [Photo]
    private var memos: [Memo]
    private(set) var list: [PhotoMemo]

    init(photos: [Photo], memos: [Memo]) {
        self.photos = photos
        self.memos = memos
        list = PhotoMemo.newestFirst(photos: photos, memos: memos)
    }

    /// 보이는 순서. 메모가 여러 개인 사진은 처음 나온 자리에 한 번만 있다.
    var photoIds: [Photo.ID] {
        var seen: Set<Photo.ID> = []
        return list.map(\.photo.id).filter { seen.insert($0).inserted }
    }

    mutating func apply(_ savedEdits: [SavedEdit]) {
        photos.apply(savedEdits)
        memos.apply(savedEdits)
        list = PhotoMemo.newestFirst(photos: photos, memos: memos)
    }
}

struct PhotoMemo: Identifiable, Sendable {
    let photo: Photo
    let memo: Memo

    var id: Memo.ID { memo.id }

    /// 사진에 남긴 메모. 날짜에 남긴 메모는 날짜별 보기에서 읽는다. 최근에 쓴 순서다.
    static func newestFirst(photos: [Photo], memos: [Memo]) -> [PhotoMemo] {
        let photosById = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        return memos.newestFirst.compactMap { memo in
            memo.attachedPhotoId.flatMap { photosById[$0] }.map { PhotoMemo(photo: $0, memo: memo) }
        }
    }
}

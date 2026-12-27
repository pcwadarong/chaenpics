import SwiftUI

struct MemosScreen: View {
    /// 메모에서 연 사진의 뒤로 버튼에 쓰는 이름. 사진 화면은 이 길로 오면 메모를 읽으러 온 것이라 정보가 열린 채로 시작한다.
    static let origin = "메모"

    let repository: any PhotoRepository
    let open: (FolderRoute) -> Void

    @State private var loader: Loader<MemoCollection>

    init(repository: any PhotoRepository, editor: PhotoEditor, open: @escaping (FolderRoute) -> Void) {
        self.repository = repository
        self.open = open
        _loader = State(initialValue: Loader(editor: editor) {
            async let photos = repository.allPhotos()
            async let memos = repository.memos()
            return try await MemoCollection(photos: photos, memos: memos)
        })
    }

    var body: some View {
        SubScreen(title: "메모", meta: loader.value?.countText) {
            LoadableView(loader: loader, failureMessage: "메모를 불러오지 못했어요") { memos in
                if memos.entries.isEmpty {
                    MessageText("아직 쓴 메모가 없어요")
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(memos.entries) { entry in
                            Button {
                                if let day = entry.day {
                                    open(.day(day))
                                } else if let photo = entry.photo {
                                    open(.photo(photo.id, in: memos.photoIds, from: Self.origin))
                                }
                            } label: {
                                row(entry)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.screenMargin)
                }
            }
        }
    }

    private func row(_ entry: MemoEntry) -> some View {
        HStack(alignment: .top, spacing: 0) {
            if let photo = entry.photo {
                ThumbnailView(photoId: photo.id, editJson: photo.editJson, repository: repository)
                    .frame(width: 88)
                    .frame(minHeight: 88)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.caption)
                    .font(Theme.Fonts.meta(.small))
                    .foregroundStyle(Theme.Colors.pencil)
                Text(entry.memo.body)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .card()
        .contentShape(.rect)
    }
}

/// 사진과 하루에 남긴 메모 전부.
struct MemoCollection: Sendable, PhotoEditable {
    /// 지운 메모를 되돌리면 목록에서 빠졌던 사진이 다시 들어와서 모든 사진을 들고 있는다.
    private var photos: [Photo]
    private var memos: [Memo]
    private(set) var entries: [MemoEntry]

    init(photos: [Photo], memos: [Memo]) {
        self.photos = photos
        self.memos = memos
        entries = MemoEntry.newestFirst(photos: photos, memos: memos)
    }

    /// 사진 메모의 사진을 보이는 순서대로. 메모가 여러 개인 사진은 처음 나온 자리에 한 번만 있다.
    var photoIds: [Photo.ID] {
        var seen: Set<Photo.ID> = []
        return entries.filter { $0.day == nil }.compactMap(\.photo?.id).filter { seen.insert($0).inserted }
    }

    var countText: String { memoCountText(photos: photoIds.count, days: entries.count { $0.day != nil }) }

    mutating func apply(_ savedEdits: [SavedEdit]) {
        photos.apply(savedEdits)
        memos.apply(savedEdits)
        entries = MemoEntry.newestFirst(photos: photos, memos: memos)
    }
}

struct MemoEntry: Identifiable, Sendable {
    let memo: Memo
    /// 사진 메모는 그 사진, 날짜 메모는 달력 칸에 보이는 그날의 대표 사진. 사진이 없는 날이면 nil이다.
    let photo: Photo?
    /// 날짜 메모일 때만 있다.
    let day: Date?

    var id: Memo.ID { memo.id }

    /// 메모 위에 적는 날짜와 장소. 날짜 메모는 "그날 메모 · 2026.10.02"다.
    var caption: String {
        day.map { "그날 메모 · \(DayText.dotted($0.gmtDay))" } ?? photo?.dayAndPlace ?? ""
    }

    /// 최근에 쓴 순서. 휴지통에 있는 사진의 메모는 빠진다.
    static func newestFirst(photos: [Photo], memos: [Memo]) -> [MemoEntry] {
        let photosById = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        let days = PhotoDays(photos: photos, memos: memos)
        return memos.newestFirst.compactMap { memo in
            if let day = memo.day { return MemoEntry(memo: memo, photo: days.day(day).cover, day: day) }
            guard case .photo(let photoId) = memo.owner, let photo = photosById[photoId] else { return nil }
            return MemoEntry(memo: memo, photo: photo, day: nil)
        }
    }
}

/// "212장 · 하루 3개". 사진 메모는 사진 수로, 날짜 메모는 메모 수로 센다.
func memoCountText(photos: Int, days: Int) -> String {
    days == 0 ? photos.photoCountText : "\(photos.photoCountText) · 하루 \(days.countText)개"
}

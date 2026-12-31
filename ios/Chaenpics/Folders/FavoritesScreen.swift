import SwiftUI

struct FavoritesScreen: View {
    let repository: any PhotoRepository
    let editor: PhotoEditor
    /// 위젯으로 즐겨찾기 안의 사진을 열 때만 있다.
    @Binding var opening: InPlaceOpening?
    let open: (FolderRoute) -> Void

    @State private var model: FavoritesModel
    /// 고르는 중이 아니면 nil이다. 즐겨찾기를 끄거나 휴지통으로 보내 빠진 사진은 고른 것에서도 빠진다(`selectsPhotos`).
    @State private var selection: PhotoSelection?
    /// 위젯으로 연 사진의 칸. 넘겨 보다 돌아오면 마지막 사진의 칸으로 바뀐다.
    @State private var reveal: GridReveal?
    @State private var shownCache = ShownCache()

    init(
        repository: any PhotoRepository, editor: PhotoEditor, opening: Binding<InPlaceOpening?> = .constant(nil),
        open: @escaping (FolderRoute) -> Void
    ) {
        self.repository = repository
        self.editor = editor
        _opening = opening
        self.open = open
        _model = State(initialValue: FavoritesModel(repository: repository, editor: editor))
    }

    var body: some View {
        let loader = model.loader
        // 휴지통으로 보내는 중인 사진은 칸과 장 수에서 뺀다. 실패하면 돌아온다(`BatchSender`).
        let trashing = editor.batchSender.trashingIds(shownEditCount: loader.appliedEditCount)
        let shown = loader.value.map { shownCache.value(of: $0, hiding: trashing) }
        let cells = shown?.cells ?? []
        let sections = shown.map { [PhotoGridSection(id: "photos", cells: $0.cells)] }
        // 사진을 열 때만 늘어놓는다. 고르는 동안 다시 그릴 때마다 모든 사진을 훑지 않는다.
        let photoIds = { cells.flatMap { $0.photos.map(\.id) } }

        PhotoSelectionArea(
            selection: $selection, cells: cells, destinations: model, editor: editor, repository: repository,
            tagForm: { photos in
                loader.value.map { BatchTagForm(photos: photos, tags: $0.allTags, tagIds: $0.tagIds(of: photos), editor: editor) }
            },
            reload: loader.load
        ) {
            SubScreen(title: "즐겨찾기", meta: shown?.photoCount.photoCountText) {
                // 꾹 눌러 고르기를 몰라도 고를 수 있고, 고르는 동안에는 이 자리가 선택 취소다. 폴더 화면과 같다.
                SelectToggle(selection: $selection)
                    .disabled(selection == nil && cells.isEmpty)
            } content: {
                LoadableView(loader: loader, failureMessage: "즐겨찾기를 불러오지 못했어요") { _ in
                    if let sections, !cells.isEmpty {
                        PhotoGrid(
                            sections: sections, repository: repository, editCount: loader.appliedEditCount,
                            actions: .init(open: { open(Self.route($0.id, in: photoIds())) }, toggleStack: { _ in }),
                            selection: $selection,
                            reveal: reveal,
                            revealed: { reveal = nil }
                        )
                    } else {
                        MessageText("즐겨찾기한 사진이 없어요")
                    }
                }
            }
        }
        // 고른 사진을 모두 즐겨찾기에서 빼면 "선택 취소"를 누를 사진도 없다. 고르는 중으로 두면 빈 선택 막대만 남는다.
        .onChange(of: cells.isEmpty) { _, isEmpty in if isEmpty { selection = nil } }
        .opensInPlace($opening, sections: sections, reveal: $reveal) { photoId, isAlone in
            open(isAlone ? .photo(photoId, in: [photoId], from: Self.origin) : Self.route(photoId, in: photoIds()))
        }
    }

    private static let origin = "즐겨찾기"

    private static func route(_ photoId: Photo.ID, in photoIds: [Photo.ID]) -> FolderRoute {
        .photo(photoId, in: photoIds, from: origin)
    }
}

/// 같은 사진에서 같은 것을 보내는 중이면 전에 묶은 칸을 쓴다. 1만 장에서 한 장을 빼고 다시 묶는 데 25ms쯤(Debug) 들어,
/// 보내는 동안 그릴 때마다 하면 끊긴다. 값만 들고 화면을 다시 그리게 하지 않는다(`DaysScreen`의 `ShownCache`와 같다).
@MainActor
private final class ShownCache {
    private var made: (version: UUID, trashing: Set<Photo.ID>, value: FavoritePhotos.Shown)?

    func value(of favorites: FavoritePhotos, hiding trashing: Set<Photo.ID>) -> FavoritePhotos.Shown {
        // 보내는 것이 없으면 들고 있는 칸을 그대로 받아 견줄 것이 없다.
        guard !trashing.isEmpty else { return favorites.shown(hiding: trashing) }
        if let made, made.version == favorites.version, made.trashing == trashing { return made.value }
        let value = favorites.shown(hiding: trashing)
        made = (favorites.version, trashing, value)
        return value
    }
}

/// 즐겨찾기 화면이 읽는 값과, 고른 사진을 옮길 폴더 만들기.
@MainActor
struct FavoritesModel: MoveDestinations {
    let loader: Loader<FavoritePhotos>
    private let repository: any PhotoRepository

    init(repository: any PhotoRepository, editor: PhotoEditor) {
        self.repository = repository
        loader = Loader(editor: editor) { try await FavoritePhotos.fetch(from: repository) }
    }

    var tree: FolderTree? { loader.value?.tree }
    var inboxId: Folder.ID? { loader.value?.inboxId }

    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder {
        try await loader.createFolder(name: name, parentId: parentId, in: repository) { $0.addFolder($1) }
    }

    func reloadTree() async { await loader.load() }
}

/// 즐겨찾기를 켜거나 끈 사진이 다시 읽지 않아도 들어오고 빠지게 모든 사진을 들고 있는다.
/// 고른 사진을 옮기고 태그를 바꾸는 시트가 쓰는 폴더와 태그도 들고 있다(`DaysLibrary`와 같다).
struct FavoritePhotos: Sendable, PhotoEditable {
    typealias Shown = (cells: [PhotoGridCell], photoCount: Int)

    /// 읽거나 바꿀 때마다 새로 정한다. 화면이 보내는 사진을 뺀 칸을 다시 묶을지 이것으로 정한다(`ShownCache`).
    private(set) var version = UUID()
    private var all: [Photo]
    private(set) var photos: [Photo]
    /// 머리글 없이 사진만 늘어놓은 칸. RAW와 함께 찍은 사진은 한 칸이다. 사진이 바뀔 때만 만든다.
    private var cells: [PhotoGridCell]
    private(set) var tree: FolderTree
    let inboxId: Folder.ID
    private var folders: [Folder]
    private var tags: [Tag]
    private var tagIdsByPhoto: [Photo.ID: Set<Tag.ID>]

    init(all: [Photo], folders: [Folder], tags: [Tag], photoTags: [PhotoTag], inboxId: Folder.ID) {
        self.all = all
        self.folders = folders
        self.tags = tags
        self.inboxId = inboxId
        tagIdsByPhoto = Dictionary(grouping: photoTags, by: \.photoId).mapValues { Set($0.map(\.tagId)) }
        photos = all.favoritesByNewest
        cells = PhotoGridCell.cells(photos)
        tree = FolderTree(folders: folders, photos: all)
    }

    /// 사진이 많아도 화면이 멈추지 않게 메인 스레드 밖에서 계산한다.
    nonisolated static func fetch(from repository: any PhotoRepository) async throws -> FavoritePhotos {
        async let photos = repository.allPhotos()
        async let folders = repository.folders()
        async let tags = repository.tags()
        async let photoTags = repository.photoTags()
        async let inboxId = repository.inboxFolderId()
        return try await FavoritePhotos(all: photos, folders: folders, tags: tags, photoTags: photoTags, inboxId: inboxId)
    }

    /// 휴지통으로 보내는 중인 사진을 뺀 칸과 장 수. 보내는 것이 없으면 들고 있는 칸을 그대로 줘서,
    /// 고르는 동안 화면을 다시 그릴 때마다 1만 장을 훑지 않는다.
    /// 칸이 아니라 사진을 빼고 다시 묶는다. RAW와 함께 찍은 사진은 한 장만 보낼 수 있어서, 남은 한 장이 혼자 칸이 된다.
    func shown(hiding trashing: Set<Photo.ID>) -> Shown {
        guard !trashing.isEmpty else { return (cells, photos.count) }
        let photos = photos.filter { !trashing.contains($0.id) }
        return (PhotoGridCell.cells(photos), photos.count)
    }

    var allTags: [Tag] { tags.inChipOrder }

    func tagIds(of photos: [Photo]) -> [Photo.ID: Set<Tag.ID>] {
        Dictionary(uniqueKeysWithValues: photos.map { ($0.id, tagIdsByPhoto[$0.id] ?? []) })
    }

    mutating func addFolder(_ folder: Folder) {
        // 만들기 응답보다 먼저 끝난 읽기에 이미 들어 있을 수 있다.
        guard !folders.contains(where: { $0.id == folder.id }) else { return }
        folders.append(folder)
        tree = FolderTree(folders: folders, photos: all)
    }

    mutating func apply(_ savedEdits: [SavedEdit]) {
        version = UUID()
        all.apply(savedEdits)
        photos = all.favoritesByNewest
        cells = PhotoGridCell.cells(photos)
        for saved in savedEdits {
            switch saved {
            case .photo, .trashed, .restored, .memos, .links, .faces: break
            case .tags(let photoId, let choices): tagIdsByPhoto[photoId, default: []].apply(choices)
            case .newTag(let tag):
                if let index = tags.firstIndex(where: { $0.id == tag.id }) {
                    tags[index] = tag
                } else {
                    tags.append(tag)
                }
            case .removedTag(let tagId): tags.removeAll { $0.id == tagId }
            }
        }
        tree = FolderTree(folders: folders, photos: all)
    }
}

extension [Photo] {
    /// 즐겨찾기한 사진. 최근에 찍은 순서다.
    var favoritesByNewest: [Photo] {
        filter(\.favorite).sorted { ($0.takenAt, $0.id) > ($1.takenAt, $1.id) }
    }
}

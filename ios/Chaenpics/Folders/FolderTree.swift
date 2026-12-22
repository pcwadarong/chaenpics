import Foundation

/// 폴더의 부모 관계와 사진을 묶어, 하위 폴더까지 합친 값을 계산한다.
struct FolderTree: Sendable {
    private let foldersById: [Folder.ID: Folder]
    private let childrenByParent: [Folder.ID?: [Folder]]
    private let photosByFolder: [Folder.ID: [Photo]]

    init(folders: [Folder], photos: [Photo]) {
        foldersById = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        childrenByParent = Dictionary(grouping: folders, by: \.parentId)
        photosByFolder = Dictionary(grouping: photos, by: \.folderId)
    }

    /// 바로 아래 폴더. nil이면 맨 위 폴더.
    func children(of folderId: Folder.ID?) -> [Folder] {
        childrenByParent[folderId] ?? []
    }

    func folder(_ id: Folder.ID) -> Folder? { foldersById[id] }

    /// 맨 위 폴더부터 이 폴더까지.
    func path(to folder: Folder) -> [Folder] {
        (folder.parentId.flatMap { foldersById[$0] }.map(path) ?? []) + [folder]
    }

    /// "여행 / 2026.10 제주"
    func pathText(to folder: Folder) -> String { path(to: folder).map(\.name).joined(separator: " / ") }

    /// 하위 폴더의 사진까지 센 수.
    func photoCount(in folder: Folder) -> Int {
        children(of: folder.id).reduce(photosByFolder[folder.id]?.count ?? 0) { $0 + photoCount(in: $1) }
    }

    func descendants(of folder: Folder) -> [Folder] {
        children(of: folder.id).flatMap { [$0] + descendants(of: $0) }
    }

    /// 하위 폴더의 사진까지 모두.
    func allPhotos(in folder: Folder) -> [Photo] {
        ([folder] + descendants(of: folder)).flatMap { photosByFolder[$0.id] ?? [] }
    }

    func card(for folder: Folder) -> FolderCard {
        let subfolders = descendants(of: folder)
        return FolderCard(
            folder: folder,
            subfolderCount: subfolders.count,
            updatedAt: ([folder] + subfolders).map(\.updatedAt).max() ?? folder.updatedAt,
            photos: allPhotos(in: folder)
        )
    }
}

extension FolderTree {
    /// 폴더 나무의 한 줄.
    struct Row: Identifiable, Equatable {
        let folder: Folder
        let depth: Int
        let photoCount: Int
        /// 하위 폴더가 없으면 nil이다.
        let isExpanded: Bool?

        var id: Folder.ID { folder.id }
    }

    /// 펼친 폴더까지 위에서부터. `isHidden`인 폴더는 그 아래까지 뺀다.
    func rows(expanded: Set<Folder.ID>, hiding isHidden: (Folder) -> Bool = { _ in false }) -> [Row] {
        func rows(in parentId: Folder.ID?, depth: Int) -> [Row] {
            children(of: parentId)
                .filter { !isHidden($0) }
                .sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }
                .flatMap { folder in
                    let isExpanded = children(of: folder.id).isEmpty ? nil : expanded.contains(folder.id)
                    return [Row(folder: folder, depth: depth, photoCount: photoCount(in: folder), isExpanded: isExpanded)]
                        + (isExpanded == true ? rows(in: folder.id, depth: depth + 1) : [])
                }
        }
        return rows(in: nil, depth: 0)
    }
}

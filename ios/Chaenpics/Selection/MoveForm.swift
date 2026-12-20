import Observation

/// 사진을 옮길 폴더 나무. 새로 만든 폴더가 바로 나오게 시트를 연 화면이 읽은 값을 그대로 쓴다.
@MainActor
protocol MoveDestinations {
    var tree: FolderTree? { get }
    var inboxId: Folder.ID? { get }
    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder
}

/// 고른 사진을 옮길 폴더를 고르고 옮기는 순서. 폴더를 새로 만드는 것과 옮기는 것은 따로 저장해서, 옮기기만 실패하면 옮기기만 다시 한다.
@MainActor @Observable
final class MoveForm: Identifiable {
    private(set) var recommendation: FolderRecommendation?
    let newFolder = NewFolderForm()

    private var expandedIds: Set<Folder.ID> = []
    private let picker: BatchPicker
    private let destinations: any MoveDestinations

    init(photos: [Photo], model: any MoveDestinations, editor: PhotoEditor) {
        picker = BatchPicker(photos: photos, editor: editor)
        destinations = model
        recommendation = tree.flatMap { FolderRecommendation(for: photos, in: $0) }
        if let recommendation {
            pick(recommendation.folder)
            expandedIds.insert(recommendation.folder.id)
        }
    }

    private var tree: FolderTree? { destinations.tree }
    private var inboxId: Folder.ID? { destinations.inboxId }

    var photos: [Photo] { picker.photos }
    /// 고른 폴더로 옮기는 일. 고른 폴더가 없으면 nil이다.
    var batch: BatchForm? { picker.batch }
    var isMoving: Bool { picker.isSaving }

    var destination: Folder? {
        guard case .move(let folder) = batch?.target.action else { return nil }
        return folder
    }

    var isSaving: Bool { isMoving || newFolder.isSaving }
    var isUncertain: Bool { picker.isUncertain }
    /// 폴더를 고르거나 만들 수 있는지.
    var canPick: Bool { picker.canPick && !isSaving }
    var canMove: Bool { picker.canSave && !isSaving }

    /// 받은 편지함에는 하위 폴더를 만들지 않는다.
    var canCreateFolder: Bool { canPick && (destination == nil || destination?.id != inboxId) }

    func pick(_ folder: Folder) {
        guard canPick, folder.id != destination?.id else { return }
        setDestination(folder)
    }

    /// 고른 폴더를 다시 누르면 맨 위에도 새 폴더를 만들 수 있게 고른 것을 푼다.
    func toggle(_ folder: Folder) {
        guard canPick else { return }
        if folder.id == destination?.id { picker.pick(nil) } else { pick(folder) }
    }

    func toggleExpansion(of folder: Folder) { expandedIds.formSymmetricDifference([folder.id]) }

    /// 고른 폴더 안에 만들고, 만든 폴더를 고른다. 사진은 아직 옮기지 않는다.
    func createFolder(name: String) async throws {
        setDestination(try await destinations.createFolder(name: name, parentId: destination?.id))
    }

    private func setDestination(_ folder: Folder) {
        picker.pick(.move(to: folder))
        expandedIds.formUnion(tree?.path(to: folder).dropLast().map(\.id) ?? [])
    }

    /// 누른 순간에 잠그고 옮기기를 시작한다. 옮겼으면 true, 옮길 수 없는 때면 nil이다.
    func startMoving() -> Task<Bool, Never>? {
        let before = photos
        guard canMove, let moving = picker.startSaving() else { return nil }
        return Task {
            let isDone = await moving.value
            if photos != before { recommendation = tree.flatMap { FolderRecommendation(for: photos, in: $0) } }
            return isDone
        }
    }

    func startMovingToRecommended() -> Task<Bool, Never>? {
        guard let folder = recommendation?.folder else { return nil }
        pick(folder)
        // 다른 폴더로 옮기는 중이면 고른 폴더가 그대로다.
        guard destination?.id == folder.id else { return nil }
        return startMoving()
    }
}

/// 시트에 보이는 글.
extension MoveForm {
    struct Row: Identifiable, Equatable {
        let folder: Folder
        let depth: Int
        let photoCount: Int
        /// 하위 폴더가 없으면 nil이다.
        let isExpanded: Bool?

        var id: Folder.ID { folder.id }
    }

    /// 펼친 폴더까지 위에서부터.
    var rows: [Row] {
        guard let tree else { return [] }
        func rows(in parentId: Folder.ID?, depth: Int) -> [Row] {
            tree.children(of: parentId)
                .filter { !isFullInbox($0) }
                .sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }
                .flatMap { folder in
                    let isExpanded = tree.children(of: folder.id).isEmpty ? nil : expandedIds.contains(folder.id)
                    return [Row(folder: folder, depth: depth, photoCount: tree.photoCount(in: folder), isExpanded: isExpanded)]
                        + (isExpanded == true ? rows(in: folder.id, depth: depth + 1) : [])
                }
        }
        return rows(in: nil, depth: 0)
    }

    /// 고른 사진이 모두 받은 편지함에 있으면, 옮길 곳도 새 폴더를 만들 곳도 아니다.
    private func isFullInbox(_ folder: Folder) -> Bool {
        folder.id == inboxId && photos.allSatisfy { $0.folderId == folder.id }
    }

    var title: String { "\(photos.count.photoCountText) 옮기기" }

    /// "지금: 받은 편지함", "지금: 폴더 3곳"
    var origin: String? {
        let folders = Set(photos.map(\.folderId)).compactMap { tree?.folder($0) }
        guard let tree, let first = folders.first else { return nil }
        return "지금: " + (folders.count == 1 ? tree.pathText(to: first) : "폴더 \(folders.count.countText)곳")
    }

    var recommendedPath: String? { recommendation.flatMap { tree?.pathText(to: $0.folder) } }

    var recommendedTarget: BatchTarget? {
        recommendation.map { BatchTarget(action: .move(to: $0.folder), photos: photos) }
    }

    /// 새 폴더가 어디에 만들어지는지.
    var creationHint: String {
        guard let destination else { return "아래에서 고른 폴더 안에 만들어져요. 고르지 않으면 맨 위에 만들어져요" }
        return destination.id == inboxId ? "받은 편지함 안에는 폴더를 만들 수 없어요" : "\(destination.name) 폴더 안에 만들어져요"
    }

    /// 추천 폴더에는 바로 위에 버튼이 있어, 알릴 것이 생겼을 때만 아래에도 보여준다.
    var showsMoveBar: Bool {
        guard let batch else { return false }
        return destination?.id != recommendation?.folder.id || batch.errorMessage != nil || !batch.isConfirming
    }

    var errorMessage: String? { picker.errorMessage(uncertain: "이미 옮겨졌을 수 있어 다른 폴더는 고를 수 없어요") }
}

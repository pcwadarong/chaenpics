import Observation

/// 고른 사진을 옮길 폴더를 고르고 옮기는 순서. 폴더를 새로 만드는 것과 옮기는 것은 따로 저장해서, 옮기기만 실패하면 옮기기만 다시 한다.
@MainActor @Observable
final class MoveForm: Identifiable {
    /// 고른 사진. 옮기기 직전에 다시 읽은 값이 다르면 그 값으로 바뀐다.
    private(set) var photos: [Photo]
    private(set) var recommendation: FolderRecommendation?
    /// 고른 폴더로 옮기는 일. 고른 폴더가 없으면 nil이다.
    private(set) var batch: BatchForm?
    let newFolder = NewFolderForm()

    /// 옮기기를 누른 순간부터 끝날 때까지. `batch`의 저장은 조금 늦게 시작해서, 그 전에 눌린 다른 버튼이 옮길 폴더를 바꿀 수 있다.
    private(set) var isMoving = false
    private var expandedIds: Set<Folder.ID> = []
    /// 시트가 내려가는 동안에도 다른 폴더의 버튼이 눌린다. 또 옮기면 방금 고른 폴더가 아닌 곳에 들어간다.
    private var isMoved = false
    private let model: FolderDetailModel
    private let editor: PhotoEditor

    init(photos: [Photo], model: FolderDetailModel, editor: PhotoEditor) {
        self.photos = photos
        self.model = model
        self.editor = editor
        recommendation = tree.flatMap { FolderRecommendation(for: photos, in: $0) }
        if let recommendation {
            pick(recommendation.folder)
            expandedIds.insert(recommendation.folder.id)
        }
    }

    /// 새로 만든 폴더가 바로 나오게 폴더 화면이 읽은 값을 그대로 쓴다.
    private var tree: FolderTree? { model.loader.value?.tree }
    private var inboxId: Folder.ID? { model.loader.value?.inboxId }

    var destination: Folder? {
        guard case .move(let folder) = batch?.target.action else { return nil }
        return folder
    }

    var isSaving: Bool { isMoving || newFolder.isSaving }
    /// 응답을 받지 못해 옮겨졌는지 모른다. 이때 다른 폴더를 고르면 앞의 옮기기를 되돌릴 기록이 남지 않아, 같은 폴더로만 다시 보낸다.
    var isUncertain: Bool { batch?.isUncertain == true }
    /// 폴더를 고르거나 만들 수 있는지.
    var canPick: Bool { !isSaving && !isUncertain && !isMoved }
    var canMove: Bool { batch?.isReady == true && batch?.isConfirming == true && !isSaving }

    /// 받은 편지함에는 하위 폴더를 만들지 않는다.
    var canCreateFolder: Bool { canPick && (destination == nil || destination?.id != inboxId) }

    func pick(_ folder: Folder) {
        guard canPick, folder.id != destination?.id else { return }
        setDestination(folder)
    }

    /// 고른 폴더를 다시 누르면 맨 위에도 새 폴더를 만들 수 있게 고른 것을 푼다.
    func toggle(_ folder: Folder) {
        guard canPick else { return }
        if folder.id == destination?.id { batch = nil } else { pick(folder) }
    }

    func toggleExpansion(of folder: Folder) { expandedIds.formSymmetricDifference([folder.id]) }

    /// 고른 폴더 안에 만들고, 만든 폴더를 고른다. 사진은 아직 옮기지 않는다.
    func createFolder(name: String) async throws {
        setDestination(try await model.createFolder(name: name, parentId: destination?.id))
    }

    private func setDestination(_ folder: Folder) {
        batch = BatchForm(target: BatchTarget(action: .move(to: folder), photos: photos), editor: editor)
        expandedIds.formUnion(tree?.path(to: folder).dropLast().map(\.id) ?? [])
    }

    /// 누른 순간에 잠그고 옮기기를 시작한다. 옮겼으면 true, 옮길 수 없는 때면 nil이다.
    func startMoving() -> Task<Bool, Never>? {
        guard canMove, let batch else { return nil }
        isMoving = true
        return Task {
            defer { isMoving = false }
            return await move(batch)
        }
    }

    private func move(_ batch: BatchForm) async -> Bool {
        let isDone = await batch.save()
        isMoved = isDone
        if !isDone, batch.target.photos != photos {
            photos = batch.target.photos
            recommendation = tree.flatMap { FolderRecommendation(for: photos, in: $0) }
        }
        return isDone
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

    var errorMessage: String? {
        guard isUncertain, let message = batch?.errorMessage, !isSaving else { return batch?.errorMessage }
        return "\(message)\n이미 옮겨졌을 수 있어 다른 폴더는 고를 수 없어요. 다시 시도하거나, 닫고 확인해 주세요"
    }
}

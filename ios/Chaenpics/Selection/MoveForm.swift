import Observation

/// 사진을 옮길 폴더 나무. 새로 만든 폴더가 바로 나오게 시트를 연 화면이 읽은 값을 그대로 쓴다.
@MainActor
protocol MoveDestinations {
    var tree: FolderTree? { get }
    var inboxId: Folder.ID? { get }
    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder
    /// 폴더 나무를 다시 읽고 끝날 때까지 기다린다.
    func reloadTree() async
}

/// 고른 사진을 옮길 폴더를 고르고 옮기는 순서. 폴더를 새로 만드는 것과 옮기는 것은 따로 저장해서, 옮기기만 실패하면 옮기기만 다시 한다.
@MainActor @Observable
final class MoveForm: Identifiable {
    private(set) var recommendation: FolderRecommendation?
    let newFolder = NewFolderForm()
    /// 추천한 여행 폴더가 아직 없을 때 만드는 일. 손으로 만드는 칸과 오류 글이 섞이지 않게 따로 둔다.
    let recommendedFolder = NewFolderForm()

    private var expandedIds: Set<Folder.ID> = []
    private let picker: BatchPicker
    private let destinations: any MoveDestinations
    private let homes: [Coordinate]

    /// `homes`는 설정 탭에서 정한 집과 자주 가는 곳이다. 비었으면 집에서 먼 여행은 추천하지 않는다.
    init(photos: [Photo], model: any MoveDestinations, editor: PhotoEditor, homes: [Coordinate] = []) {
        picker = BatchPicker(photos: photos, editor: editor)
        destinations = model
        self.homes = homes
        recommendation = recommend(for: photos)
        switch recommendation?.destination {
        case .existing(let folder):
            pick(folder)
            expandedIds.insert(folder.id)
        case .new(_, let parent):
            // 새 폴더가 들어갈 자리를 보여 준다. 고르지는 않아 아래 옮기기 막대는 뜨지 않는다.
            expandedIds.insert(parent.id)
        case nil:
            break
        }
    }

    private func recommend(for photos: [Photo]) -> FolderRecommendation? {
        tree.flatMap { FolderRecommendation(for: photos, in: $0, homes: homes) }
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

    var isSaving: Bool { isMoving || newFolder.isSaving || recommendedFolder.isSaving }
    var isUncertain: Bool { picker.isUncertain }
    /// 폴더를 고르거나 만들 수 있는지.
    var canPick: Bool { picker.canPick && !isSaving }
    /// 지금 폴더를 고르면 옮길 사진이 없어 false다.
    var canMove: Bool { picker.canSave && !isSaving && batch?.hasPhotosToChange == true }

    /// 새 폴더 이름 칸을 열었는지. 연 동안은 옮기기 버튼을 숨겨, 쓰던 이름과 다른 폴더(고른 폴더)로 옮기지 않게 한다.
    private(set) var isAddingFolder = false

    var canCreateFolder: Bool { canPick }

    /// 새 폴더가 들어갈 폴더. 고른 폴더 안이고, 고른 것이 없거나 받은 편지함이면(하위 폴더를 두지 않는다) 맨 위다.
    /// 지금 폴더를 골랐을 때도 그 안이다. 옮길 곳은 아니지만 폴더를 나누는 자리다.
    var newFolderParent: Folder? { destination?.id == inboxId ? nil : destination }

    /// 이름 칸을 연다. 칸은 만들어질 자리(고른 폴더 바로 아래)에 놓여 어디에 만드는지를 자리로 보여 준다.
    /// 부모가 접힌 폴더 안에 있어도 보이게 맨 위부터 부모까지 모두 펼친다.
    func startAddingFolder() {
        guard canCreateFolder else { return }
        if let parent = newFolderParent { expandedIds.formUnion(tree?.path(to: parent).map(\.id) ?? [parent.id]) }
        isAddingFolder = true
    }

    /// 칸을 닫는다. 쓰던 이름은 남겨 다시 열 때 보인다. 만드는 중에는 닫지 않는다.
    func stopAddingFolder() {
        guard !newFolder.isSaving else { return }
        isAddingFolder = false
    }

    /// 지금 폴더도 고를 수 있다. 그 안에 새 폴더를 만들 자리로 쓰고, 옮길 사진이 없어 옮기기 막대는 뜨지 않는다.
    func pick(_ folder: Folder) {
        guard canPick, folder.id != destination?.id else { return }
        setDestination(folder)
    }

    /// 고른 폴더를 다시 누르면 맨 위에도 새 폴더를 만들 수 있게 고른 것을 푼다.
    /// 이름을 쓰던 중이면 칸을 닫는다. 칸은 고른 폴더를 따라가지 않는다.
    func toggle(_ folder: Folder) {
        guard canPick else { return }
        stopAddingFolder()
        if folder.id == destination?.id { picker.pick(nil) } else { pick(folder) }
    }

    /// 칸이 열린 동안 칸이 든 폴더의 윗폴더를 접으면 칸이 보이지 않게 되니 닫는다.
    func toggleExpansion(of folder: Folder) {
        expandedIds.formSymmetricDifference([folder.id])
        if isAddingFolder, !expandedIds.contains(folder.id), let parent = newFolderParent,
           tree?.path(to: parent).dropLast().contains(where: { $0.id == folder.id }) == true {
            stopAddingFolder()
        }
    }

    /// 고른 폴더 안에 만들고, 만든 폴더를 고른다. 사진은 아직 옮기지 않는다.
    func createFolder(name: String) async throws {
        setDestination(try await destinations.createFolder(name: name, parentId: newFolderParent?.id))
        isAddingFolder = false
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
            if photos != before { recommendation = recommend(for: photos) }
            return isDone
        }
    }

    func startMovingToRecommended() -> Task<Bool, Never>? {
        // 칸을 연 채 두면 옮기기 막대가 숨어 실패 문구가 보이지 않는다.
        if canPick { stopAddingFolder() }
        switch recommendation?.destination {
        case .existing(let folder):
            pick(folder)
            // 다른 폴더로 옮기는 중이면 고른 폴더가 그대로다.
            guard destination?.id == folder.id else { return nil }
            return startMoving()
        case .new(let name, let parent):
            return startCreatingAndMoving(name: name, in: parent)
        case nil:
            return nil
        }
    }

    /// 추천한 여행 폴더를 만들고 바로 옮긴다. 만들기만 되고 옮기기가 실패하면 폴더는 남고,
    /// 추천이 그 폴더를 가리키게 바뀌어 다시 누르면 옮기기만 한다.
    private func startCreatingAndMoving(name: String, in parent: Folder) -> Task<Bool, Never>? {
        guard canPick else { return nil }
        recommendedFolder.name = name
        guard let creating = recommendedFolder.startSaving(with: { [weak self] name in
            guard let self else { return }
            do {
                setDestination(try await destinations.createFolder(name: name, parentId: parent.id))
            } catch PhotoRepositoryError.folderNameTaken {
                // 다른 기기에서 먼저 만들어 나무에만 없던 폴더다. 다시 읽어 추천이 그 폴더를 가리키게 한다.
                // 그대로 두면 다시 눌러도 같은 이름으로 만들려다 같은 오류만 되풀이한다.
                await destinations.reloadTree()
                recommendation = recommend(for: photos)
                throw PhotoRepositoryError.folderNameTaken
            }
        }) else { return nil }
        return Task {
            guard await creating.value else { return false }
            recommendation = recommend(for: photos)
            guard let moving = startMoving() else { return false }
            return await moving.value
        }
    }
}

/// 시트에 보이는 글.
extension MoveForm {
    typealias Row = FolderTree.Row

    /// 펼친 폴더까지 위에서부터.
    var rows: [Row] { tree?.rows(expanded: expandedIds) ?? [] }

    /// 고른 사진이 모두 들어 있는 폴더. 흐리게 "지금 폴더"로 두고, 골라도 옮길 사진이 없어 새 폴더를 만들 자리로만 쓴다.
    /// 여러 폴더에서 골랐으면 없다.
    var currentFolderId: Folder.ID? {
        let ids = Set(photos.map(\.folderId))
        return ids.count == 1 ? ids.first : nil
    }

    /// 이름 칸이 놓일 자리. 새 폴더가 들어갈 폴더의 줄 바로 다음이고, 맨 위에 만들면 목록 끝이다(`after`가 nil).
    /// 부모 줄이 보이지 않으면 nil이다. 칸을 엉뚱한 자리(목록 끝)에 그리지 않는다.
    var newFolderSlot: (after: Folder.ID?, depth: Int)? {
        guard let parent = newFolderParent else { return (nil, 0) }
        guard let row = rows.first(where: { $0.id == parent.id }) else { return nil }
        return (row.id, row.depth + 1)
    }

    /// 이름 칸이 화면에 있는지. 칸을 열었고 들어갈 자리가 보일 때다.
    var showsNewFolder: Bool { isAddingFolder && newFolderSlot != nil }

    var title: String { "\(photos.count.photoCountText) 옮기기" }

    /// "지금: 받은 편지함", "지금: 폴더 3곳"
    var origin: String? {
        let folders = Set(photos.map(\.folderId)).compactMap { tree?.folder($0) }
        guard let tree, let first = folders.first else { return nil }
        return "지금: " + (folders.count == 1 ? tree.pathText(to: first) : "폴더 \(folders.count.countText)곳")
    }

    /// "여행 / 2026.10 제주". 아직 없는 폴더면 만들 자리 뒤에 이름을 붙인다.
    var recommendedPath: String? {
        guard let tree else { return nil }
        switch recommendation?.destination {
        case .existing(let folder): return tree.pathText(to: folder)
        case .new(let name, let parent): return "\(tree.pathText(to: parent)) / \(name)"
        case nil: return nil
        }
    }

    /// 이미 있는 폴더일 때만 있다. 새 폴더에는 모든 사진이 옮겨진다.
    var recommendedTarget: BatchTarget? {
        recommendation?.folder.map { BatchTarget(action: .move(to: $0), photos: photos) }
    }

    /// 추천 버튼의 글. "3장 여기로 옮기기", "3장 새 폴더로 옮기기"
    var recommendedButtonTitle: String {
        if recommendedFolder.isSaving || (isMoving && destination != nil && destination?.id == recommendation?.folder?.id) {
            return "옮기는 중"
        }
        guard recommendation?.folder != nil else { return "\(photos.count.photoCountText) 새 폴더로 옮기기" }
        return "\((recommendedTarget?.changingPhotos.count ?? 0).photoCountText) 여기로 옮기기"
    }

    /// 추천 버튼을 누를 수 있는지.
    var canMoveToRecommended: Bool {
        guard let folder = recommendation?.folder else { return canPick }
        return destination?.id == folder.id ? canMove : canPick
    }

    /// 추천 폴더에는 바로 위에 버튼이 있어, 알릴 것이 생겼을 때만 아래에도 보여준다.
    /// 이름 칸이 열린 동안은 숨기지만, 실패 문구는 이 막대에만 나오니 오류가 있으면 남긴다.
    /// 옮길 사진이 없으면(지금 폴더를 골랐거나 모두 이미 그 폴더에 있음) 고르지 않았을 때처럼 막대를 두지 않는다.
    var showsMoveBar: Bool {
        guard let batch, !showsNewFolder || batch.errorMessage != nil else { return false }
        guard batch.hasPhotosToChange || batch.errorMessage != nil else { return false }
        return destination?.id != recommendation?.folder?.id || batch.errorMessage != nil || !batch.isConfirming
    }

    var errorMessage: String? { picker.errorMessage(uncertain: "이미 옮겨졌을 수 있어 다른 폴더는 고를 수 없어요") }

    /// 아래 버튼 앞에 붙는 폴더. "블로그 대기로", "간직으로". 버튼 글은 "블로그 대기로 2장 옮기기"가 된다.
    var destinationLead: String? { destination.map { $0.name + $0.name.directionParticle } }
}

extension String {
    /// 이 말 뒤에 붙는 "로"나 "으로". 받침이 없거나 ㄹ이면 "로"다.
    /// 숫자는 읽는 소리로, 로마자는 끝 글자로 어림한다("2026으로", "London으로").
    var directionParticle: String {
        guard let last = unicodeScalars.last else { return "로" }
        if (0xAC00...0xD7A3).contains(last.value) {
            let final = (last.value - 0xAC00) % 28
            return final == 0 || final == 8 ? "로" : "으로"
        }
        // 0 영, 3 삼, 6 육은 받침이 있다. 1 일, 7 칠, 8 팔은 ㄹ이다.
        if let digit = Int(String(last)) { return [0, 3, 6].contains(digit) ? "으로" : "로" }
        if last.properties.isAlphabetic, last.isASCII {
            return "aeiouylAEIOUYL".unicodeScalars.contains(last) ? "로" : "으로"
        }
        return "로"
    }
}

import Observation

/// 저장소에서 읽어 오는 값의 상태. 실패를 빈 값으로 보여주지 않으려고 따로 둔다.
enum Loadable<Value: Sendable>: Sendable {
    case loading
    case loaded(Value)
    case failed
}

/// 저장소에서 값을 읽고 마지막 결과를 들고 있는다. 읽기는 겹칠 수 있고 끝나는 순서는 시작한 순서와 다를 수 있다.
@MainActor @Observable
final class Loader<Value: Sendable> {
    private(set) var state = Loadable<Value>.loading
    private(set) var isLoading = false
    /// 마지막 다시 읽기가 실패해서, 보이는 값이 예전 것일 수 있다.
    private(set) var isReloadFailed = false

    private let fetch: @Sendable () async throws -> Value
    private var latestRun = 0
    let editor: PhotoEditor?
    private let applyEdits: (inout Value, [SavedEdit]) -> Void
    private let applySimilar: (inout Value, [SimilarSave]) -> Void
    /// 읽어 온 값을 반영한 횟수. 읽기를 기다린 쪽이 그 사이에 새 목록이 왔는지 본다. 실패하거나 취소되거나 뒤의 읽기에 밀리면 늘지 않는다.
    private(set) var loadedCount = 0
    /// 보이는 값에 반영한 수정의 개수.
    private(set) var appliedEditCount = 0
    /// 보이는 값에 반영한 묶음 바꾸기의 개수(`PhotoEditor.similarSaves`).
    private var appliedSimilarCount = 0

    init(_ fetch: @escaping @Sendable () async throws -> Value) {
        self.fetch = fetch
        editor = nil
        applyEdits = { _, _ in }
        applySimilar = { _, _ in }
    }

    /// 다른 화면에서 저장한 수정까지 반영한다. 다시 읽기가 늦거나 실패해도 바꾼 사진이 예전 값으로 보이지 않는다.
    init(editor: PhotoEditor, _ fetch: @escaping @Sendable () async throws -> Value) where Value: PhotoEditable {
        self.fetch = fetch
        self.editor = editor
        applyEdits = { $0.apply($1) }
        applySimilar = { _, _ in }
    }

    /// 비슷한 사진 묶음을 보여주는 값은 다른 화면에서 바꾼 묶음까지 반영한다.
    init(editor: PhotoEditor, _ fetch: @escaping @Sendable () async throws -> Value) where Value: PhotoEditable & SimilarEditable {
        self.fetch = fetch
        self.editor = editor
        applyEdits = { $0.apply($1) }
        applySimilar = { $0.apply($1) }
    }

    var savedEditCount: Int { editor?.savedEdits.count ?? 0 }
    /// 폴더를 지우거나 블로그 글 주소를 바꾸거나 그것을 되돌린 횟수. 답에 폴더가 통째로 오지 않아 고칠 값이 없으니
    /// 바뀌면 다시 읽는다(`LoadsModifier`).
    var folderChangeCount: Int { (editor?.folderDeleter.changeCount ?? 0) + (editor?.folderBlogLinker.changeCount ?? 0) }
    var savedSimilarCount: Int { editor?.similarSaves.count ?? 0 }

    var value: Value? {
        guard case .loaded(let value) = state else { return nil }
        return value
    }

    /// 가장 나중에 시작한 읽기만 반영한다. 먼저 시작한 읽기는 그 뒤에 바뀐 값을 모른다.
    func load() async {
        latestRun += 1
        let run = latestRun
        let editCountAtStart = savedEditCount
        let similarCountAtStart = savedSimilarCount
        isLoading = true
        defer {
            if run == latestRun { isLoading = false }
        }

        do {
            // 한 화면이 읽는 목록은 모두 같은 시점의 것이어야 한다(`SnapshotRead`).
            let value = try await SnapshotRead.together(fetch)
            guard run == latestRun else { return }
            state = .loaded(value)
            loadedCount += 1
            isReloadFailed = false
            // 읽는 동안 저장한 수정은 이 값에 없을 수 있다. 이미 들어 있어도 같은 값을 다시 쓸 뿐이다.
            appliedEditCount = editCountAtStart
            appliedSimilarCount = similarCountAtStart
            applySavedEdits()
            applyUnsavedFolderNames()
        } catch {
            // 화면을 떠나며 취소된 읽기는 실패가 아니다. 에러 종류로 가르면, 화면에 있는데 요청만 끊겼을 때
            // 불러오는 중에서 멈춘다.
            guard run == latestRun, !Task.isCancelled else { return }
            // 이미 보이던 값이 있으면 다시 읽기에 실패해도 지우지 않는다.
            if value == nil { state = .failed } else { isReloadFailed = true }
        }
    }

    func retry() async {
        guard !isLoading else { return }
        await load()
    }

    func applySavedEdits() {
        guard var value, let editor else { return }
        let hasEdits = appliedEditCount < editor.savedEdits.count
        let hasSimilar = appliedSimilarCount < editor.similarSaves.count
        guard hasEdits || hasSimilar else { return }
        if hasEdits { applyEdits(&value, Array(editor.savedEdits[appliedEditCount...])) }
        if hasSimilar { applySimilar(&value, Array(editor.similarSaves[appliedSimilarCount...])) }
        appliedEditCount = editor.savedEdits.count
        appliedSimilarCount = editor.similarSaves.count
        state = .loaded(value)
    }

    /// 보이는 값에서 다시 계산할 수 있는 것만 바꾼다. 앞서 시작한 읽기는 버리지 않는다. 그 읽기가 오면 새로 계산한 값으로 덮어도 된다.
    /// 다시 계산한 값에도 보내는 중인 폴더 이름을 얹는다.
    func refresh(_ change: (inout Value) -> Void) {
        guard var value else { return }
        change(&value)
        state = .loaded(value)
        applyUnsavedFolderNames()
    }

    /// 다른 화면에서 시작하거나 끝낸 폴더 이름 바꾸기까지 반영한다(`LoadsModifier`).
    var unsavedFolderNames: [Folder.ID: UnsavedFolderName] { editor?.unsavedFolderNames ?? [:] }

    /// 보내는 중인 폴더 이름이 바뀌었을 때. 새로 생기기만 했으면 바로 얹고, 끝난 바꾸기가 있으면 다시 읽는다.
    /// 다른 화면에서 바꾸다 실패하면 이 화면에 얹어 둔 이름이 남아서다. 성공했으면 받아 둔 목록에 새 이름이 들어 있다.
    func folderNamesChanged(from old: [Folder.ID: UnsavedFolderName]) async {
        let current = unsavedFolderNames
        if old.keys.allSatisfy({ current[$0] != nil }) {
            applyUnsavedFolderNames()
        } else {
            await load()
        }
    }

    /// 보내는 중인 폴더 이름을 얹는다. 받아 둔 목록은 답이 온 뒤에야 바뀌어서, 그사이 읽으면 옛 이름이 온다.
    private func applyUnsavedFolderNames() {
        guard let names = editor?.unsavedFolderNames, !names.isEmpty, var named = value as? any FolderRenamable else { return }
        named.applyFolderNames(names.mapValues(\.name))
        if let value = named as? Value { state = .loaded(value) }
    }

    /// 다시 읽기 전에 보이는 값을 먼저 바꾼다. 앞서 시작한 읽기는 이 변경을 모르므로 버린다.
    func update(_ change: (inout Value) -> Void) {
        guard var value else { return }
        change(&value)
        latestRun += 1
        isLoading = false
        state = .loaded(value)
    }
}

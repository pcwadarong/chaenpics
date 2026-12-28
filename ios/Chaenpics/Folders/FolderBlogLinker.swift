import Foundation
import Observation

/// 여행 폴더의 블로그 글 주소를 보내고 되돌린다. 편집기가 들고 있어 화면을 떠나도 끝까지 보낸다.
///
/// ```
/// 시트 "연결"·메뉴 "빼기" ─→ 보이는 주소를 먼저 바꾼다(Loader.linkBlog)
///     send ─┬─ 성공 ─→ 되돌리기 알림(done), 떠 있는 화면이 다시 읽는다(changeCount)
///           └─ 실패 ─→ 보이던 주소로 돌리고 알림창(failure). 폴더 이름 바꾸기와 같은 길이다
/// ```
@MainActor @Observable
final class FolderBlogLinker {
    /// 보낸 것과 그 앞의 주소. 되돌리기 알림에 쓴다.
    struct Done: Identifiable {
        let change: FolderBlogChange
        let folderName: String
        let before: String?
        var id: PhotoChange.ID { change.id }
    }

    /// 알림창에 띄울 실패.
    struct Failure: Equatable {
        let title: String
        let message: String
    }

    private(set) var done: [Done] = []
    var failure: Failure?
    /// 보내거나 되돌릴 때마다 는다. 떠 있는 화면이 다시 읽는다(`LoadsModifier`). 답에 폴더가 통째로 오지 않는다.
    private(set) var changeCount = 0

    private let repository: any PhotoRepository

    init(repository: any PhotoRepository) {
        self.repository = repository
    }

    /// 저장했으면 true. 실패하면 `failure`에 남긴다. 다시 보낼 때는 서버가 같은 변경 id로 처음 답을 주므로(`sendRetrying`) 두 번 쓰지 않는다.
    func send(_ folder: Folder, url: String?) async -> Bool {
        let action = FolderBlogAction(before: folder.blogUrl, after: url)
        defer { changeCount += 1 }
        do {
            let change = try await repository.setFolderBlogUrl(folder.id, to: url, changeId: PhotoChange.newId())
            done.append(Done(change: change, folderName: folder.name, before: folder.blogUrl))
            return true
        } catch {
            failure = Failure(title: "블로그 글을 \(action.failedVerb)", message: Self.message(for: error))
            return false
        }
    }

    /// 되돌린 뒤 답만 잃고 다시 누르면 서버는 `already_undone`이다. 되돌려진 것이라 같은 정리를 한다.
    /// 그 뒤에 주소가 또 바뀌었으면 `folderChangedLater`를 그대로 던진다(`UndoForm`이 "그 뒤에 폴더가 바뀌어"로 알린다).
    func undo(_ done: Done) async throws {
        do {
            _ = try await repository.undoChange(id: done.id, confirmedCount: nil)
        } catch PhotoRepositoryError.alreadyUndone {
            // 앞서 보낸 되돌리기가 저장됐다.
        }
        self.done.removeAll { $0.id == done.id }
        changeCount += 1
    }

    /// 되돌리기 알림이 사라지면 앞의 것도 함께 잊는다. 하나만 지우면 지난 알림이 다시 나온다.
    func expire(_ id: PhotoChange.ID) {
        if done.last?.id == id { done = [] }
    }

    private static func message(for error: any Error) -> String {
        switch error {
        case PhotoRepositoryError.folderNotTrip: "여행 폴더에만 블로그 글을 연결할 수 있어요"
        case PhotoRepositoryError.folderNotFound: "폴더가 이미 없어요"
        case PhotoRepositoryError.blogURLInvalid: FolderBlogAddress.Problem.malformed.message
        default: "다시 시도해 주세요"
        }
    }
}

/// 연결, 바꾸기, 빼기. 알림과 실패의 글이 갈린다.
enum FolderBlogAction: Equatable {
    case link, change, unlink

    init(before: String?, after: String?) {
        self = after == nil ? .unlink : before == nil ? .link : .change
    }

    var failedVerb: String {
        switch self {
        case .link: "연결하지 못했어요"
        case .change: "바꾸지 못했어요"
        case .unlink: "빼지 못했어요"
        }
    }

    var doneVerb: String {
        switch self {
        case .link: "연결했어요"
        case .change: "바꿨어요"
        case .unlink: "뺐어요"
        }
    }
}

extension Loader where Value: FolderRenamable {
    /// 보이는 주소를 먼저 바꾸고 보낸다. 실패하면 보이던 주소로 돌리고, 끝나면 다시 읽는다(`FolderBlogLinker.changeCount`).
    /// 폴더 값을 통째로 바꿔 끼우는 `renameFolder(_:)`를 같이 쓴다. 이름 바꾸기와 같은 자리에 같은 방식으로 얹는다.
    func linkBlog(_ folder: Folder, to url: String?) async {
        guard let linker = editor?.folderBlogLinker else { return }
        update { $0.renameFolder(folder.linkingBlog(url)) }
        if !(await linker.send(folder, url: url)) {
            update { $0.renameFolder(folder) }
        }
    }
}

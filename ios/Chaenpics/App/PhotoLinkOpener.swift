import Observation
import UIKit

/// 위젯에서 누른 사진 주소(`PhotoDeepLink`)를 받아 열 사진과 그 사진을 넘겨 볼 목록(`Place`)을 정한다. 열 수 없으면 화면 아래에 짧게 알린다.
/// 여는 일은 폴더 탭(`FolderHomeScreen`)이, 떠 있는 시트를 닫고 탭을 옮기는 일은 `RootView`가 한다.
@MainActor
@Observable
final class PhotoLinkOpener {
    /// 위젯이 사진을 고른 곳에서 지금 그 사진이 든 목록. 폴더 탭의 그 화면을 열고 그 화면이 사진을 연다.
    enum Place: Hashable {
        /// 사진이 바로 든 폴더. `parents`는 맨 위 폴더부터 바로 위 폴더까지다(`FolderRoute.folder`).
        case folder(Folder, parents: [Folder])
        case favorites
        case tag(Tag.ID)
    }

    enum Outcome: Equatable {
        /// `place`가 nil이면 그 사진 한 장만 연다. 고른 곳이 없는 옛 주소와, 사진의 폴더를 찾지 못했을 때다.
        case open(Photo.ID, in: Place?)
        /// 주소가 사진 모양이 아니거나 저장소에 없다(완전히 지웠다).
        case notFound
        case trashed
        /// 저장 중이거나 쓰던 글이 있어 닫지 못하게 막은 시트가 떠 있다. 닫으면 글이 사라지거나 저장 결과를 볼 곳이 없어진다.
        case busy
        /// 고른 사진이 있다. 폴더 탭의 화면을 바꾸면 고른 것이 말없이 사라진다.
        case selecting
        /// 저장소를 읽지 못했다. 다시 누르면 열릴 수 있다.
        case failed

        var message: String? {
            switch self {
            case .open: nil
            case .notFound: "사진을 찾을 수 없어요"
            case .trashed: "휴지통에 있는 사진이에요"
            case .failed: "사진을 불러오지 못했어요"
            case .busy: "쓰던 것을 마치고 다시 눌러 주세요"
            case .selecting: "고르기를 마치고 다시 눌러 주세요"
            }
        }
    }

    /// 같은 사진을 두 번 눌러도 다시 열리게 누를 때마다 다른 값이다.
    struct Opening: Equatable {
        let photoId: Photo.ID
        var place: Place?
        let id = UUID()
    }

    /// 같은 문구로 다시 알려도 사라지기까지 처음부터 다시 세게 알릴 때마다 다른 값이다.
    struct Notice: Equatable {
        let message: String
        /// 닫기를 막은 시트가 떠 있을 때의 알림. 탭 막대 위에 두면 시트에 가려서 시트 위에 그린다(`OverSheetNotice`).
        var showsOverSheets = false
        let id = UUID()
    }

    /// 마지막으로 열 사진. 비우지 않는다. 루트 화면과 폴더 탭이 같은 바뀜을 각자 보는데, 한쪽이 비우면 다른 쪽이 놓친다.
    private(set) var opening: Opening?
    /// 폴더 탭이 처리한 마지막 요청. 폴더 탭은 다시 나타날 때마다 `opening`을 처음 보듯 다시 보는데(`onChange(initial:)`),
    /// 그때 같은 요청으로 길을 다시 쌓으면 막 연 사진이 빠지거나 닫은 사진이 또 열린다. 폴더 탭 화면이 다시 만들어져도
    /// 남게 여기에 둔다. 화면을 다시 그릴 일이 아니라 관찰하지 않는다.
    @ObservationIgnored private var handledOpeningId: UUID?
    private(set) var notice: Notice?
    /// 어느 탭에서든 고른 사진이나 정리 항목이 있는지. `RootView`가 알려 준다. 고르기만 켜고 아무것도 안 골랐으면 거짓이라
    /// 열어도 잃는 것이 없다(휴지통의 폴더 칸 화면은 늘 고르는 모양이다).
    var hasPickedPhotos = false

    private let repository: any PhotoRepository
    /// 떠 있는 시트를 지금 닫아도 되는지. 시험은 막힌 시트를 흉내 내려고 바꾼다.
    private let canDismissPresented: @MainActor () -> Bool
    private var task: Task<Void, Never>?

    init(repository: any PhotoRepository, canDismissPresented: @escaping @MainActor () -> Bool = PhotoLinkOpener.canDismissPresented) {
        self.repository = repository
        self.canDismissPresented = canDismissPresented
    }

    /// 앞서 누른 주소를 아직 찾는 중이면 그것은 버린다. 마지막에 누른 사진이 열려야 한다.
    func open(_ url: URL) {
        task?.cancel()
        task = Task {
            let outcome = await Self.resolve(url, in: repository)
            guard !Task.isCancelled else { return }
            show(outcome)
        }
    }

    /// 열 사진이 있어도 닫기를 막은 시트가 있거나 고른 사진이 있으면 열지 않고 알리기만 한다. 사용자가 그 일을 마치고 위젯을 다시 누르면 된다.
    func show(_ outcome: Outcome) {
        var outcome = outcome
        if case .open = outcome, !canDismissPresented() { outcome = .busy }
        if case .open = outcome, hasPickedPhotos { outcome = .selecting }
        notice = outcome.message.map { Notice(message: $0, showsOverSheets: outcome == .busy) }
        if case .open(let photoId, let place) = outcome { opening = Opening(photoId: photoId, place: place) }
    }

    func closeNotice() { notice = nil }

    /// 아직 처리하지 않은 요청이면 처리한 것으로 적고 돌려준다. 같은 요청은 한 번만 나온다.
    /// 같은 사진의 위젯을 다시 누르면 새 요청이라 다시 나온다.
    func takeOpening() -> Opening? {
        guard let opening, opening.id != handledOpeningId else { return nil }
        handledOpeningId = opening.id
        return opening
    }

    /// 받아 둔 목록(`allPhotos`)에서 먼저 찾아 네트워크 없이도 연다. 목록에 없을 때만 한 장을 물어 휴지통인지 없는지 가린다.
    /// RAW+JPEG 묶음이면 휴지통 밖에 남은 것 중 표지를 연다. 사진 화면이 묶음을 표지 한 장으로 넘기기 때문이다.
    static func resolve(_ url: URL, in repository: any PhotoRepository) async -> Outcome {
        guard let link = PhotoDeepLink.link(from: url) else { return .notFound }
        let id = link.photoId
        let live: [Photo]
        do { live = try await repository.allPhotos() } catch { return .failed }
        let photo: Photo
        if let found = live.first(where: { $0.id == id }) {
            photo = cover(of: found, in: live) ?? found
        } else {
            do {
                let one = try await repository.photo(id: id)
                if let cover = cover(of: one, in: live) {
                    photo = cover
                } else if one.deletedAt == nil {
                    photo = one
                } else {
                    return .trashed
                }
            } catch PhotoRepositoryError.photoNotFound {
                return .notFound
            } catch {
                return .failed
            }
        }
        guard let source = link.source else { return .open(photo.id, in: nil) }
        // 목록을 읽지 못해도 사진은 연다. 사진 한 장만 열 뿐 다른 사진을 열지 않는다.
        return .open(photo.id, in: await place(of: photo, from: source, in: repository))
    }

    /// 위젯이 고른 곳에 사진이 아직 들어 있으면 그 목록, 아니면 사진이 지금 바로 든 폴더다.
    /// 폴더 위젯도 그 폴더가 아니라 바로 든 폴더를 연다. 폴더 화면은 하위 폴더의 사진을 보이지 않아서다.
    /// 모두 받아 둔 목록에서 읽어 서버에 묻지 않는다.
    static func place(of photo: Photo, from source: WidgetSource, in repository: any PhotoRepository) async -> Place? {
        switch source {
        case .favorites where photo.favorite:
            return .favorites
        case .tag(let tagId):
            let tags = (try? await repository.tags()) ?? []
            let photoTags = (try? await repository.photoTags()) ?? []
            if tags.contains(where: { $0.id == tagId }), photoTags.contains(PhotoTag(photoId: photo.id, tagId: tagId)) {
                return .tag(tagId)
            }
        case .favorites, .folder:
            break
        }
        guard let folders = try? await repository.folders() else { return nil }
        let tree = FolderTree(folders: folders, photos: [])
        guard let folder = tree.folder(photo.folderId) else { return nil }
        return .folder(folder, parents: Array(tree.path(to: folder).dropLast()))
    }

    /// `PhotoLibrary.bundleMembers(of:)`와 같은 순서로 묶어서 사진 화면과 같은 표지를 고른다. 묶음이 아니면 nil이다.
    private static func cover(of photo: Photo, in live: [Photo]) -> Photo? {
        guard let bundleId = photo.bundleId else { return nil }
        return live.filter { $0.bundleId == bundleId }.sorted { $0.id < $1.id }.bundleGroups.first?.first
    }

    /// 떠 있는 시트와 그 위에 겹친 시트 중 하나라도 닫기를 막았으면 false다.
    /// `interactiveDismissDisabled`가 켜는 값이 `isModalInPresentation`이다(SheetScaffold의 저장 중, 쓰던 글).
    static func canDismissPresented() -> Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for window in scenes.flatMap(\.windows) {
            var presented = window.rootViewController?.presentedViewController
            while let controller = presented {
                if controller.isModalInPresentation || controller.children.contains(where: \.isModalInPresentation) {
                    return false
                }
                presented = controller.presentedViewController
            }
        }
        return true
    }

    /// 어느 탭에서 띄웠든 떠 있는 시트와 확인 창을 모두 닫는다. `canDismissPresented()`가 참일 때만 부른다. 폴더 탭으로 옮겨도 다른 탭의 시트는 그 위에 남기 때문이다.
    /// 닫히지 않은 시트 아래에서 사진 화면을 열면 사용자는 아무 일도 없었다고 본다.
    static func dismissPresentedScreens() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for window in scenes.flatMap(\.windows) where window.rootViewController?.presentedViewController != nil {
            window.rootViewController?.dismiss(animated: false)
        }
    }
}

/// 위젯을 누른 주소를 앱 화면(`RootView`)이 생길 때까지 맡아 둔다. 로그인 화면이 떠 있는 동안 누른 주소도 로그인한 뒤에 연다.
/// 앱 화면은 로그인한 뒤에야 만들어져, 그 화면이 주소를 받으면 로그인 전에 누른 것을 놓친다.
@MainActor
@Observable
final class PhotoLinkInbox {
    struct Received: Equatable {
        let url: URL
        let id = UUID()
    }

    /// 아직 열지 않은 마지막 주소. 여러 번 누르면 마지막 것만 남는다.
    private(set) var received: Received?

    func receive(_ url: URL) { received = Received(url: url) }

    /// 꺼내면 비운다. 로그아웃했다 다시 로그인해도 예전에 누른 사진이 다시 열리지 않는다.
    func take() -> URL? {
        defer { received = nil }
        return received?.url
    }
}

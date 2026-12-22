import Observation
import UIKit

/// 위젯에서 누른 사진 주소(`PhotoDeepLink`)를 받아 열 사진을 정한다. 열 수 없으면 화면 아래에 짧게 알린다.
/// 여는 일은 폴더 탭(`FolderHomeScreen`)이, 떠 있는 시트를 닫고 탭을 옮기는 일은 `RootView`가 한다.
@MainActor
@Observable
final class PhotoLinkOpener {
    enum Outcome: Equatable {
        case open(Photo.ID)
        /// 주소가 사진 모양이 아니거나 저장소에 없다(완전히 지웠다).
        case notFound
        case trashed
        /// 저장 중이거나 쓰던 글이 있어 닫지 못하게 막은 시트가 떠 있다. 닫으면 글이 사라지거나 저장 결과를 볼 곳이 없어진다.
        case busy
        /// 저장소를 읽지 못했다. 다시 누르면 열릴 수 있다.
        case failed

        var message: String? {
            switch self {
            case .open: nil
            case .notFound: "사진을 찾을 수 없어요"
            case .trashed: "휴지통에 있는 사진이에요"
            case .failed: "사진을 불러오지 못했어요"
            case .busy: "쓰던 것을 마치고 다시 눌러 주세요"
            }
        }
    }

    /// 같은 사진을 두 번 눌러도 다시 열리게 누를 때마다 다른 값이다.
    struct Opening: Equatable {
        let photoId: Photo.ID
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
    private(set) var notice: Notice?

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

    /// 열 사진이 있어도 닫기를 막은 시트가 있으면 열지 않고 알리기만 한다. 사용자가 그 시트를 마치고 위젯을 다시 누르면 된다.
    func show(_ outcome: Outcome) {
        var outcome = outcome
        if case .open = outcome, !canDismissPresented() { outcome = .busy }
        notice = outcome.message.map { Notice(message: $0, showsOverSheets: outcome == .busy) }
        if case .open(let photoId) = outcome { opening = Opening(photoId: photoId) }
    }

    func closeNotice() { notice = nil }

    /// 받아 둔 목록(`allPhotos`)에서 먼저 찾아 네트워크 없이도 연다. 목록에 없을 때만 한 장을 물어 휴지통인지 없는지 가린다.
    /// RAW+JPEG 묶음이면 휴지통 밖에 남은 것 중 표지를 연다. 사진 화면이 묶음을 표지 한 장으로 넘기기 때문이다.
    static func resolve(_ url: URL, in repository: any PhotoRepository) async -> Outcome {
        guard let id = PhotoDeepLink.photoId(from: url) else { return .notFound }
        let live: [Photo]
        do { live = try await repository.allPhotos() } catch { return .failed }
        if let photo = live.first(where: { $0.id == id }) { return .open(cover(of: photo, in: live)?.id ?? id) }
        do {
            let photo = try await repository.photo(id: id)
            if let cover = cover(of: photo, in: live) { return .open(cover.id) }
            return photo.deletedAt == nil ? .open(id) : .trashed
        } catch PhotoRepositoryError.photoNotFound {
            return .notFound
        } catch {
            return .failed
        }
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

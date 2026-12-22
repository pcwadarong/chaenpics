import Foundation
import Observation

/// 사진 앱에서 지우는 데 필요한 것. 서버를 쓰는 빌드에만 있다.
struct LibraryDeletionTools: Sendable {
    let eraser: any PhotoLibraryEraser
    /// 서버의 지금 목록. 받아 둔 목록을 주지 않고, 받지 못하면 던진다.
    let server: @MainActor @Sendable () async throws -> LibraryDeletionTarget.Server
}

/// 사진 앱에서 지우는 순서. 서버에서 확인하고, 장 수를 보여주고, 누르면 한 번 더 확인한 뒤 지운다(AGENTS 0-6).
/// 지우기 직전에 다시 확인한 사진이 보여준 사진과 하나라도 다르면 아무것도 지우지 않고 새 장 수를 다시 확인받는다.
@MainActor @Observable
final class DeleteFromLibraryForm: Identifiable {
    enum Step: Equatable {
        case checking
        /// 서버나 사진 앱, 업로드 기록을 읽지 못했다. 지우지 않는다.
        case unchecked(String)
        case checked(LibraryDeletionTarget)
    }

    private(set) var step = Step.checking
    /// 지우기를 요청한 뒤에만 있다.
    private(set) var result: LibraryErasure?

    private let ids: [LibraryAsset.ID]
    private let library: any PhotoLibrarySource
    private let queue: UploadQueue
    private let tools: LibraryDeletionTools
    private let saving = ConfirmedSave(
        failureMessage: "지우지 못했어요. 사진 앱의 사진은 그대로예요",
        // 사진 앱 지우기에는 서버의 "지우는 중" 상태가 없어 쓰이지 않는다.
        purgingMessage: ""
    )

    /// - Parameter ids: 지울지 볼 사진. 서버와 사진 앱에서 확인해 지울 수 있는 것만 남긴다.
    init(ids: [LibraryAsset.ID], library: any PhotoLibrarySource, queue: UploadQueue, tools: LibraryDeletionTools) {
        self.ids = ids
        self.library = library
        self.queue = queue
        self.tools = tools
    }

    var target: LibraryDeletionTarget? {
        if case let .checked(target) = step { target } else { nil }
    }

    var isSaving: Bool { saving.isSaving }
    var isReady: Bool { saving.isReady }
    /// 장 수를 보여주고 누르기를 기다리는 중. 이때만 지우기 버튼이 있다.
    var isConfirming: Bool { saving.isConfirming }
    var errorMessage: String? { saving.errorMessage }

    /// 시트를 열 때와 다시 확인할 때. 지울 사진이 있으면 장 수 확인을 기다린다.
    func check() async {
        guard saving.isReady else { return }
        step = .checking
        saving.pickAgain()
        do {
            let target = try await read()
            step = .checked(target)
            if !target.assets.isEmpty { saving.confirm() }
        } catch {
            step = .unchecked(Self.message(for: error))
        }
    }

    /// 요청을 보냈으면 true. 사용자가 시스템 확인창에서 거절했어도 true이고, 그 결과는 `result`에 있다.
    func erase() async -> Bool {
        guard isConfirming, let confirmed = target, !confirmed.assets.isEmpty else { return false }
        return await saving.save {
            let now = try await read()
            guard now.ids == confirmed.ids else { throw TargetChanged(target: now) }
            result = await tools.eraser.erase(confirmed.ids)
        } changedMessage: { error in
            switch error {
            case let changed as TargetChanged:
                step = .checked(changed.target)
                return changed.target.changedMessage(from: confirmed)
            default:
                // 다시 확인하지 못한 채 같은 장 수로 이어서 누르지 않게 앞 단계로 돌린다.
                return Self.message(for: error)
            }
        }
    }

    /// 업로드 기록은 화면에 받아 둔 것이 아니라 파일에서 다시 읽는다. 그사이 다른 사진이 올라갔거나 치워졌을 수 있다.
    private func read() async throws -> LibraryDeletionTarget {
        let server: LibraryDeletionTarget.Server
        do {
            server = try await tools.server()
        } catch {
            throw CheckFailure.server(error)
        }
        let items: [UploadItem]
        do {
            try await queue.open()
            items = await queue.items
        } catch {
            throw CheckFailure.queue
        }
        let assets: [LibraryAsset]
        let cautions: [LibraryAsset.ID: LibraryCaution]
        do {
            assets = try await library.assets(ids: ids)
            // 지우기 직전에도 다시 읽어서, 확인한 뒤 사진 앱에서 고친 사진도 막는다.
            cautions = try await library.deletionCautions(of: assets.map(\.id))
        } catch {
            throw CheckFailure.library
        }
        return LibraryDeletionTarget(ids: ids, items: items, library: assets, cautions: cautions, server: server)
    }

    private enum CheckFailure: Error {
        case server(any Error)
        case queue
        case library
    }

    private struct TargetChanged: Error {
        let target: LibraryDeletionTarget
    }

    static func message(for error: any Error) -> String {
        switch error {
        // 올리는 중에는 사진이 기록될 때마다 목록이 바뀌어 끝까지 받지 못한다(`HTTPLibrarySync.reload`).
        case CheckFailure.server(let error) where error is ListChanged:
            return "서버 목록이 바뀌는 중이라 올라갔는지 확인하지 못했어요. 지우지 않았어요. 올리기가 끝난 뒤 다시 확인해 주세요"
        case CheckFailure.server(let error) where error is PendingChangesUnreadable:
            return "보내지 못한 변경을 읽지 못해 확인하지 못했어요. 지우지 않았어요. 아래 '보기'에서 그 변경을 치운 뒤 다시 확인해 주세요"
        case CheckFailure.server:
            return "서버 목록을 받지 못해 올라갔는지 확인하지 못했어요. 지우지 않았어요. 연결을 확인하고 다시 확인해 주세요"
        case CheckFailure.queue:
            return "업로드 기록을 읽지 못해 확인하지 못했어요. 지우지 않았어요"
        case CheckFailure.library:
            return "사진 앱을 읽지 못해 확인하지 못했어요. 지우지 않았어요"
        default:
            return "확인하지 못해 지우지 않았어요"
        }
    }
}

/// 시트에 보이는 글.
extension LibraryDeletionTarget {
    static let recentlyDeletedNote = "지운 사진은 사진 앱의 최근 삭제된 항목에 30일 남아요"
    /// iCloud 공유 보관함의 사진인지는 PhotoKit이 알려 주지 않아 빼지 못하고 여기서 알린다.
    static let iCloudNote = "iCloud 사진을 켰으면 같은 계정의 다른 기기에서도 지워지고, 사진이 든 모든 앨범에서 빠져요. iCloud 공유 보관함의 사진이면 함께 쓰는 사람에게서도 지워져요"

    var confirmTitle: String { "사진 앱에서 \(assets.count.photoCountText) 지우기" }

    func changedMessage(from confirmed: LibraryDeletionTarget) -> String {
        guard !assets.isEmpty else { return "확인한 뒤 바뀐 사진이 있어 지우지 않았어요. 지금은 지울 수 있는 사진이 없어요" }
        return "확인한 뒤 바뀐 사진이 있어 지우지 않았어요. 지울 수 있는 \(assets.count.photoCountText)을 다시 확인해 주세요"
    }
}

extension LibraryErasure {
    /// 결과를 그대로 알리는 줄. 지운 사진이 있으면 최근 삭제된 항목을 알린다.
    var messages: [String] {
        guard erased > 0 else {
            if remaining == 0 { return ["지울 사진이 이미 사진 앱에 없어요"] }
            return [answer == .declined ? "지우지 않았어요. 사진 앱의 사진은 그대로예요" : "사진 앱이 지우지 못했어요. 사진 앱의 사진은 그대로예요"]
        }
        let head = remaining == 0
            ? "사진 앱에서 \(erased.photoCountText)을 지웠어요"
            : "사진 앱에서 \(erased.photoCountText)을 지웠어요. \(remaining.photoCountText)은 지우지 못해 사진 앱에 그대로 있어요"
        return [head, LibraryDeletionTarget.recentlyDeletedNote]
    }
}

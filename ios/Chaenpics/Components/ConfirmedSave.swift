import Observation

/// 바꿀 값을 고르고, 장 수를 확인하고, 저장하는 순서. 여러 장을 한꺼번에 바꾸는 시트가 같이 쓴다.
@MainActor @Observable
final class ConfirmedSave {
    /// 장 수를 보여주고 확인을 기다리는 중.
    private(set) var isConfirming = false
    private(set) var isSaving = false
    /// 시트가 내려가는 동안에도 버튼이 눌린다. 또 저장하면 기록의 바꾸기 전 값이 이미 바뀐 값이라, 되돌려도 그대로다.
    private var isSaved = false
    private(set) var errorMessage: String?
    /// 완전히 지우는 중인 사진이 섞여 있어 다시 시도해도 바꿀 수 없다.
    private(set) var isPurging = false
    /// 마지막 실패가 서버가 받았는지 모르는 실패다. 다시 보낼 때는 같은 요청이어야 한다.
    private(set) var isUnanswered = false

    /// 까닭을 모르는 실패의 글. 시트 밖의 알림은 이 글 대신 짧은 글을 쓴다(`BatchSender.Sending.failureMessage`).
    let failureMessage: String
    private let purgingMessage: String

    init(failureMessage: String, purgingMessage: String) {
        self.failureMessage = failureMessage
        self.purgingMessage = purgingMessage
    }

    /// 다시 시도해도 같다. 시트에 가려진 화면 아래 알림(`ServerNotices`)에서 그 변경을 다시 보내거나 버려야 풀린다.
    static let pendingMessage = "앞서 보내지 못한 변경이 남아 있어 보내지 않았어요. 닫고 아래 '보기'에서 그 변경을 다시 보내거나 버린 뒤 다시 해 주세요"
    /// 새로 읽기 전에는 다시 시도해도 같다(`HTTPLibrarySync.acknowledgeReread`).
    static let outdatedMessage = "그사이 서버의 값이 바뀌어 보내지 않았어요. 닫고 아래 '새로 불러오기'를 누른 뒤 다시 해 주세요"
    /// 켠 직후 받아 둔 목록을 보던 쓰기다. 화면은 알림 없이 이미 새로 읽어 누를 버튼이 없다.
    static let quietlyOutdatedMessage = "그사이 서버의 값이 바뀌어 보내지 않았어요. 닫고 바뀐 값을 확인한 뒤 다시 해 주세요"
    static let unreachableMessage = "서버에 닿지 못해 저장하지 못했어요. 연결을 확인하고 다시 시도해 주세요"

    /// 다시 시도하기 전에 할 일이 있는 실패면 그것을 말한다. 아니면 nil이라 화면마다 정한 글을 쓴다.
    static func reason(for error: any Error) -> String? {
        switch error {
        case PhotoRepositoryError.pendingChangeNotSent, is PendingChangesUnreadable, is PendingChangesServerUnconfirmed,
             is PendingChangesServerMarkerBroken: pendingMessage
        case let outdated as LibraryOutdated: outdated.rereadsQuietly ? quietlyOutdatedMessage : outdatedMessage
        case let error where error.isUnreachable: unreachableMessage
        default: nil
        }
    }

    /// 서버가 받았을 수 있는 실패인지. 보내기 전에 멈춘 것(남은 변경, 새로 읽기)만 받지 않은 것이 확실하다.
    /// 닿지 못했다는 실패도 보낸 뒤 답만 못 받은 것일 수 있어 받았을 수 있다고 본다.
    static func mayHaveReached(_ error: any Error) -> Bool {
        switch error {
        case PhotoRepositoryError.pendingChangeNotSent, is PendingChangesUnreadable, is PendingChangesServerUnconfirmed,
             is PendingChangesServerMarkerBroken, is LibraryOutdated: false
        default: true
        }
    }

    /// 값을 다시 고르거나 저장할 수 있는지.
    var isReady: Bool { !isSaving && !isSaved && !isPurging }

    func confirm() {
        guard isReady else { return }
        errorMessage = nil
        isConfirming = true
    }

    func pickAgain() {
        guard isReady else { return }
        errorMessage = nil
        isConfirming = false
    }

    /// 앞 단계로 돌아갈 때. 확인은 내려놓고 안내는 남겨, 다시 넘어와도 왜 저장되지 않았는지 보인다.
    func leaveConfirmation() {
        guard isReady else { return }
        isConfirming = false
    }

    /// 보내지 않은 까닭을 알린다.
    func explain(_ message: String) {
        guard isReady else { return }
        errorMessage = message
    }

    /// 고른 값이 바뀌면 앞의 실패는 지난 일이다. 지우는 중이라는 안내는 값을 바꿔도 풀리지 않아 남긴다.
    func clearError() {
        if !isPurging { errorMessage = nil }
    }

    /// 저장했으면 true. `changedMessage`는 확인한 사진이 그 사이에 달라졌다는 에러일 때만 알릴 글을 준다.
    func save(_ store: () async throws -> Void, changedMessage: (any Error) -> String?) async -> Bool {
        guard isReady else { return false }
        isSaving = true
        errorMessage = nil
        isUnanswered = false
        defer { isSaving = false }
        do {
            try await store()
            isSaved = true
            return true
        } catch PhotoRepositoryError.photoPurging {
            isPurging = true
            errorMessage = purgingMessage
        } catch {
            if let message = changedMessage(error) {
                errorMessage = message
                // 달라진 사진을 보지 않고 이어서 누르지 않게 앞 단계로 돌아간다.
                isConfirming = false
            } else {
                errorMessage = Self.reason(for: error) ?? failureMessage
                isUnanswered = Self.mayHaveReached(error)
            }
        }
        return false
    }
}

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

    private let failureMessage: String
    private let purgingMessage: String

    init(failureMessage: String, purgingMessage: String) {
        self.failureMessage = failureMessage
        self.purgingMessage = purgingMessage
    }

    /// 다시 시도해도 같다. 남은 변경을 다시 보내거나 버리는 곳은 실패 안내 화면(#14의 다음 조각)이 만든다.
    static let pendingMessage = "앞서 저장하지 못한 변경이 있어서 보내지 않았어요"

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

    /// 고른 값이 바뀌면 앞의 실패는 지난 일이다. 지우는 중이라는 안내는 값을 바꿔도 풀리지 않아 남긴다.
    func clearError() {
        if !isPurging { errorMessage = nil }
    }

    /// 저장했으면 true. `changedMessage`는 확인한 사진이 그 사이에 달라졌다는 에러일 때만 알릴 글을 준다.
    func save(_ store: () async throws -> Void, changedMessage: (any Error) -> String?) async -> Bool {
        guard isReady else { return false }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            try await store()
            isSaved = true
            return true
        } catch PhotoRepositoryError.photoPurging {
            isPurging = true
            errorMessage = purgingMessage
        } catch PhotoRepositoryError.pendingChangeNotSent {
            errorMessage = Self.pendingMessage
        } catch {
            if let message = changedMessage(error) {
                errorMessage = message
                // 달라진 사진을 보지 않고 이어서 누르지 않게 앞 단계로 돌아간다.
                isConfirming = false
            } else {
                errorMessage = failureMessage
            }
        }
        return false
    }
}

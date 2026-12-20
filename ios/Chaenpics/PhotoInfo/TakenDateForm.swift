import Foundation
import Observation

/// 찍은 날 시트에서 고른 날짜와 저장 상태.
@MainActor @Observable
final class TakenDateForm {
    /// 찍은 곳의 달력을 GMT로 옮긴 값. `Photo.localClock`을 본다.
    var day: Date {
        didSet { if !isPurging { errorMessage = nil } }
    }
    private(set) var isSaving = false
    private(set) var errorMessage: String?
    /// 완전히 지우는 중인 사진이라 다시 시도해도 바꿀 수 없다.
    private(set) var isPurging = false

    private let photo: Photo

    init(photo: Photo) {
        self.photo = photo
        day = photo.localClock
    }

    var canSave: Bool {
        canPickDay && photo.takenAtMoved(to: day) != photo.takenAtMoved(to: photo.localClock)
    }

    var canPickDay: Bool { !isSaving && !isPurging }

    var canRevert: Bool { canPickDay && photo.takenAtOverride != nil }

    /// 저장했으면 true. 실패하면 고른 날짜를 그대로 두고 이유를 알린다.
    func save(with store: (PhotoEdits.Override<Date>) async throws -> Void) async -> Bool {
        guard canSave else { return false }
        return await send(photo.takenAtMoved(to: day), with: store)
    }

    /// 파일에 찍힌 날짜로 되돌린다.
    func revert(with store: (PhotoEdits.Override<Date>) async throws -> Void) async -> Bool {
        guard canRevert else { return false }
        return await send(.clear, with: store)
    }

    private func send(
        _ value: PhotoEdits.Override<Date>,
        with store: (PhotoEdits.Override<Date>) async throws -> Void
    ) async -> Bool {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            try await store(value)
            return true
        } catch PhotoRepositoryError.photoPurging {
            isPurging = true
            errorMessage = "완전히 지우는 중인 사진이라 날짜를 바꿀 수 없어요"
            return false
        } catch {
            errorMessage = "날짜를 바꾸지 못했어요. 다시 시도해 주세요"
            return false
        }
    }
}

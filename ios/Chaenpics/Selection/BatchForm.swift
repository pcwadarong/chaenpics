import Foundation
import Observation

/// 고른 사진을 한꺼번에 바꾸는 순서. 열자마자 장 수를 보여주고, 확인을 눌러야 저장한다.
@MainActor @Observable
final class BatchForm: Identifiable {
    private(set) var target: BatchTarget
    /// 응답을 받지 못해 저장됐는지 모른다. 이대로 닫으면 화면이 저장된 값과 다를 수 있다.
    private(set) var isUncertain = false
    private let editor: PhotoEditor
    private let changeId = PhotoChange.newId()
    private let saving: ConfirmedSave

    init(target: BatchTarget, editor: PhotoEditor) {
        self.target = target
        self.editor = editor
        saving = switch target.action {
        case .favorite: ConfirmedSave(
            failureMessage: "즐겨찾기를 바꾸지 못했어요. 다시 시도해 주세요",
            purgingMessage: "완전히 지우는 중인 사진이 있어 즐겨찾기를 바꿀 수 없어요"
        )
        case .move: ConfirmedSave(
            failureMessage: "사진을 옮기지 못했어요. 다시 시도해 주세요",
            purgingMessage: "완전히 지우는 중인 사진이 있어 옮길 수 없어요"
        )
        case .trash: ConfirmedSave(
            failureMessage: "휴지통으로 보내지 못했어요. 다시 시도해 주세요",
            purgingMessage: "완전히 지우는 중인 사진이 있어 휴지통으로 보낼 수 없어요"
        )
        case .restore: ConfirmedSave(
            failureMessage: "복구하지 못했어요. 다시 시도해 주세요",
            purgingMessage: "완전히 지우는 중인 사진은 복구할 수 없어서, 고른 사진을 하나도 복구하지 않았어요. 그 사진을 빼고 다시 골라 주세요"
        )
        }
        saving.confirm()
    }

    var isSaving: Bool { saving.isSaving }
    var isReady: Bool { saving.isReady }
    var errorMessage: String? { saving.errorMessage }
    /// 확인한 뒤에 대상이 달라지면 false가 된다. 새 장 수를 보고 다시 확인해야 저장한다.
    var isConfirming: Bool { saving.isConfirming }
    /// 달라진 대상에 더 바꿀 사진이 남지 않았을 수 있다.
    var hasPhotosToChange: Bool { !target.changingPhotos.isEmpty }

    func confirmAgain() {
        guard hasPhotosToChange else { return }
        saving.confirm()
    }

    /// 저장했으면 true.
    func save() async -> Bool {
        guard isConfirming, hasPhotosToChange else { return false }
        return await saving.save(store) { error in
            guard let changed = error as? BatchTargetChangedError else { return nil }
            defer { target = changed.target }
            return changed.target.changedMessage(from: target)
        }
    }

    private func store() async throws {
        // 응답을 받지 못한 뒤에는 다시 읽어 맞춰 보지 않는다. 이미 저장됐으면 사진이 휴지통에 있어 달라 보인다.
        // 같은 id로 다시 보내면 저장소가 두 번 바꾸지 않는다.
        if !isUncertain { try await editor.check(target) }
        isUncertain = true
        do {
            try await editor.apply(target, changeId: changeId)
            isUncertain = false
        } catch let error as PhotoRepositoryError {
            // 저장소가 거절했으면 저장되지 않은 것이다.
            isUncertain = false
            throw error
        }
    }
}

/// 시트에 보이는 글.
extension BatchTarget {
    var title: String {
        switch action {
        case .favorite: "즐겨찾기"
        case .move: "\(photos.count.photoCountText) 옮기기"
        case .trash: "휴지통으로 보내기"
        case .restore: "복구"
        }
    }

    var detail: String {
        let count = changingPhotos.count
        let target = "고른 사진 \(photos.count.photoCountText)"
        switch action {
        case .favorite(let isOn):
            guard count < photos.count else { return "\(target)을 즐겨찾기\(isOn ? "에 넣어요" : "에서 빼요")" }
            let rest = (photos.count - count).photoCountText
            return "\(target) 중 \(count.photoCountText)을 즐겨찾기"
                + (isOn ? "에 넣어요. \(rest)은 이미 들어 있어요" : "에서 빼요. \(rest)은 이미 빠져 있어요")
        case .move(let folder):
            if count == 0 { return "\(target)은 이미 \(folder.name) 폴더에 있어요" }
            guard count < photos.count else { return "\(target)을 \(folder.name) 폴더로 옮겨요" }
            return "\(target) 중 \(count.photoCountText)을 \(folder.name) 폴더로 옮겨요. "
                + "\((photos.count - count).photoCountText)은 이미 그 폴더에 있어요"
        case .trash:
            return "\(target)을 휴지통으로 보내요. 30일이 지나면 원본까지 완전히 지워져요"
        case .restore:
            return "\(target)을 원래 있던 폴더로 되돌려요"
        }
    }

    var confirmTitle: String {
        let countText = changingPhotos.count.photoCountText
        return switch action {
        case .favorite(true): "\(countText) 즐겨찾기에 넣기"
        case .favorite(false): "\(countText) 즐겨찾기에서 빼기"
        case .move: "\(countText) 옮기기"
        case .trash: "\(countText) 휴지통으로 보내기"
        case .restore: "\(countText) 복구하기"
        }
    }

    /// 확인한 대상과 달라 멈췄을 때의 글.
    func changedMessage(from confirmed: BatchTarget) -> String {
        if photos.isEmpty { return "고른 사진이 모두 이미 휴지통에 \(action == .restore ? "없어요" : "있어요")" }
        if photos.count != confirmed.photos.count { return .pickedPhotosChanged(from: confirmed.photos.count, to: photos.count) }
        let isDone = changingPhotos.isEmpty
        return switch action {
        case .favorite(true) where isDone: "고른 사진이 모두 이미 즐겨찾기에 있어요"
        case .favorite(false) where isDone: "고른 사진이 모두 이미 즐겨찾기에서 빠져 있어요"
        case .move where isDone: "고른 사진이 모두 이미 그 폴더에 있어요"
        case .move: "그 사이에 다른 폴더로 옮긴 사진이 있어서 아무것도 바꾸지 않았어요. 다시 확인해 주세요"
        case .favorite, .trash, .restore: "그 사이에 즐겨찾기가 달라져서 아무것도 바꾸지 않았어요. 다시 확인해 주세요"
        }
    }
}

extension String {
    /// 고른 사진의 장 수가 달라 멈췄을 때의 글.
    static func pickedPhotosChanged(from confirmedCount: Int, to count: Int) -> String {
        "고른 사진이 \(confirmedCount.photoCountText)에서 \(count.photoCountText)으로 달라져서 "
            + "아무것도 바꾸지 않았어요. 다시 확인해 주세요"
    }
}

import Foundation
import Observation

/// 고른 사진을 한꺼번에 바꾸는 순서. 열자마자 장 수를 보여주고, 확인을 눌러야 저장한다.
@MainActor @Observable
final class BatchForm: Identifiable {
    private(set) var target: BatchTarget
    /// 응답을 받지 못해 저장됐는지 모른다. 이대로 닫으면 화면이 저장된 값과 다를 수 있다.
    private(set) var isUncertain = false
    let editor: PhotoEditor
    /// 같은 id로는 같은 본문만 보낸다. 답을 잃은 뒤 대상이 줄어 다른 본문을 보내야 하면 새 id로 바꾼다(`settlePlace`).
    private var changeId = PhotoChange.newId()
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
        case .tags: ConfirmedSave(
            failureMessage: "태그를 바꾸지 못했어요. 다시 시도해 주세요",
            purgingMessage: "완전히 지우는 중인 사진이 있어 태그를 바꿀 수 없어요"
        )
        case .day, .days: ConfirmedSave(
            failureMessage: "날짜를 바꾸지 못했어요. 다시 시도해 주세요",
            purgingMessage: "완전히 지우는 중인 사진이 있어 날짜를 바꿀 수 없어요"
        )
        case .shift: ConfirmedSave(
            failureMessage: "시간을 밀지 못했어요. 다시 시도해 주세요",
            purgingMessage: "완전히 지우는 중인 사진이 있어 시간을 밀 수 없어요"
        )
        case .trash: ConfirmedSave(
            failureMessage: "휴지통으로 보내지 못했어요. 다시 시도해 주세요",
            purgingMessage: "완전히 지우는 중인 사진이 있어 휴지통으로 보낼 수 없어요"
        )
        case .restore: ConfirmedSave(
            failureMessage: "복구하지 못했어요. 다시 시도해 주세요",
            purgingMessage: "완전히 지우는 중인 사진은 복구할 수 없어서, 고른 사진을 하나도 복구하지 않았어요. 그 사진을 빼고 다시 골라 주세요"
        )
        case .liveVideo(let isOn): ConfirmedSave(
            failureMessage: "라이브를 \(isOn ? "켜지" : "끄지") 못했어요. 다시 시도해 주세요",
            purgingMessage: "휴지통에서 지우는 중인 사진이라 라이브를 \(isOn ? "켤" : "끌") 수 없어요"
        )
        case .place: ConfirmedSave(
            failureMessage: "장소를 넣지 못했어요. 다시 시도해 주세요",
            purgingMessage: "완전히 지우는 중인 사진이 있어 장소를 넣을 수 없어요"
        )
        }
        saving.confirm()
    }

    var isSaving: Bool { saving.isSaving }
    var isReady: Bool { saving.isReady }
    var errorMessage: String? { saving.errorMessage }
    /// 다시 하기 전에 따로 할 일이 없는 실패. 다시 보내면 된다.
    var hasPlainFailure: Bool {
        saving.errorMessage == saving.failureMessage || saving.errorMessage == ConfirmedSave.unreachableMessage
    }
    /// 답을 잃은 뒤 다시 읽어 보니 일부만 바뀌어 있었다. 무엇이 들어갔는지 몰라 더 보내지 않는다.
    private(set) var isPartlyChanged = false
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
            if case PhotoRepositoryError.liveVideoErased = error {
                // 다시 시도해도 같아서 확인 버튼을 없앤다.
                target = BatchTarget(action: target.action, photos: [])
                return .liveVideoErased
            }
            if case PhotoRepositoryError.invalidRequest = error, target.usesKeptGroups {
                // 여러 묶음을 한 요청으로 받는 서버가 아직 배포되지 않았다. 다시 보내도 같다.
                target = BatchTarget(action: target.action, photos: [])
                return "서버가 아직 여러 묶음을 한 번에 지우지 못해서 아무것도 지우지 않았어요. 묶음을 하나씩 골라 지워 주세요"
            }
            if case PhotoRepositoryError.folderNotFound = error, case .move = target.action {
                // 옮길 폴더를 그사이 지웠다. 다시 보내도 같아 확인 버튼을 없애고, 폴더 나무가 지운 폴더를 빼도록 다시 읽게 한다.
                target = BatchTarget(action: target.action, photos: [])
                editor.folderDeleter.folderWentMissing()
                return "그 폴더는 이미 없어요"
            }
            if case PhotoRepositoryError.notInGroup = error {
                target = BatchTarget(action: target.action, photos: [])
                return "그사이에 묶음이 달라져서 아무것도 지우지 않았어요. 닫고 묶음을 다시 확인해 주세요"
            }
            if let gone = error as? KeptPhotoGoneError {
                // 남길 사진을 다시 보지 않고는 이어서 보낼 수 없게 비운다.
                target = BatchTarget(action: target.action, photos: [])
                return isUncertain && !gone.isRefused
                    ? "남기려던 사진도 휴지통으로 갔거나 지워졌어요. 먼저 보낸 사진이 이미 휴지통에 있을 수 있으니 휴지통을 확인해 주세요"
                    : "남기려던 사진이 그사이에 휴지통으로 갔거나 지워져서 멈췄어요. 닫고 묶음을 다시 확인해 주세요"
            }
            if error is PlacePartlyChangedError {
                return "답을 받지 못한 사이 일부 사진의 위치가 바뀌어서 더 보내지 않았어요. 사진을 확인해 주세요"
            }
            guard let changed = error as? BatchTargetChangedError else { return nil }
            defer { target = changed.target }
            return changed.target.changedMessage(from: target)
        }
    }

    /// 다시 보내기 전에 서버에서 다시 읽은 값(`PhotoEditor.reread`)으로 이 옮기기나 삭제를 어떻게 할지 정한다.
    /// 답을 잃었으면 먼저 들어갔는지 본다.
    /// - 모두 들어갔으면 불확실한 채로 둔다. 같은 변경 id로 다시 보내면 서버가 또 바꾸지 않고 기록만 돌려준다.
    /// - 일부만 들어간 것처럼 보이면 더 보내지 않는다. 다른 길로 바뀐 것과 이 변경을 가를 수 없다.
    /// - 하나도 안 들어갔으면 보통 실패다.
    /// 안 들어간 것은 누를 때 있던 폴더에 그대로 있어야 보낸다. 삭제의 `check`는 폴더를 보지 않아,
    /// 실패한 뒤 다른 폴더로 옮긴 사진에 옛 "다시 시도"가 들어갈 수 있다.
    func settle(with current: [Photo]) {
        let folders = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0.folderId) })
        let isApplied: (Photo.ID) -> Bool
        switch target.action {
        // 휴지통에 간 사진은 다시 읽은 값에 없다.
        case .trash: isApplied = { folders[$0] == nil }
        case .move(let folder): isApplied = { folders[$0] == folder.id }
        default: return
        }
        if isUncertain {
            let applied = target.changingIds.filter(isApplied)
            if applied.count == target.changingIds.count { return }
            isUncertain = false
            if !applied.isEmpty {
                isPartlyChanged = true
                target = BatchTarget(action: target.action, photos: [])
                return
            }
        }
        let pressed = Dictionary(uniqueKeysWithValues: target.photos.map { ($0.id, $0.folderId) })
        let isMoved = target.changingIds.contains { id in folders[id].map { $0 != pressed[id] } ?? true }
        // 알림은 "그사이 사진이 바뀌어"로 바뀌고 다시 시도가 없어진다. 새 장 수는 다시 골라 확인받는다.
        if isMoved { saving.leaveConfirmation() }
    }

    /// 답을 잃은 장소 넣기를 다시 보내기 전에 서버의 지금 위치로 정한다.
    /// - 모두 보낸 그 좌표면 첫 요청이 저장됐다. 불확실한 채로 같은 id와 본문을 보내 기록만 받는다.
    /// - 모두 아직 비어 있으면 저장되지 않았다. 보통처럼 `check`를 지나 같은 본문을 보낸다.
    /// - 하나도 그 좌표가 아닌데 위치가 생기거나 없어진 사진이 있으면 `check`가 새 장 수로 다시 확인받는다. 본문이 달라져 id도 바꾼다.
    ///   앞의 id로 남은 대기 파일은 늦게 닿을 수 있어 지우지 않는다. 그 사진을 다시 보내면 "앞서 보내지 못한 변경"으로 막히고,
    ///   "보내지 못한 변경"에서 그 파일을 다시 보내 보류하거나 버린 뒤에 보낸다.
    /// - 일부만 그 좌표면 무엇이 들어갔는지 몰라 더 보내지 않는다.
    private func settlePlace(at location: Coordinate) async throws {
        let current = Dictionary(uniqueKeysWithValues: try await editor.rereadPlace(target).map { ($0.id, $0.location) })
        let sent = target.changingIds
        let saved = sent.filter { current[$0] == .some(location) }
        if saved.count == sent.count { return }
        isUncertain = false
        if sent.allSatisfy({ current[$0] == .some(nil) }) { return }
        guard saved.isEmpty else {
            isPartlyChanged = true
            target = BatchTarget(action: target.action, photos: [])
            throw PlacePartlyChangedError()
        }
        // 위치가 생긴 사진이 있어 `check`가 새 장 수로 다시 확인받는다. 새 id는 `check`가 던질 때 정한다.
    }

    private func store() async throws {
        try await editor.checkKeptPhoto(of: target)
        // 응답을 받지 못한 뒤에는 다시 읽어 맞춰 보지 않는다. 이미 저장됐으면 사진이 휴지통에 있어 달라 보인다.
        // 같은 id로 다시 보내면 저장소가 두 번 바꾸지 않는다. 뒤에서 보내는 옮기기와 삭제는 그 전에 `settle`로 정한다.
        // 장소 넣기만은 다시 읽는다. 첫 요청이 저장되지 않았으면 같은 id로 보낸 본문이 그사이 생긴 위치를 덮는다.
        if isUncertain, case .place(let place) = target.action { try await settlePlace(at: place.location) }
        if !isUncertain {
            do {
                try await editor.check(target)
            } catch let error as BatchTargetChangedError {
                // 다시 확인한 뒤의 본문은 달라진다. 앞의 id로 보낸 요청이 늦게 닿았을 수 있어 같은 id로 다른 본문을 보내지 않는다.
                if case .place = target.action { changeId = PhotoChange.newId() }
                throw error
            }
        }
        isUncertain = true
        do {
            try await editor.apply(target, changeId: changeId)
            isUncertain = false
        } catch let error as KeptPhotoGoneError where error.isRefused {
            isUncertain = false
            throw error
        } catch let error as PhotoRepositoryError {
            // 저장소가 거절했으면 저장되지 않은 것이다.
            isUncertain = false
            throw error
        }
    }
}

/// 답을 잃은 장소 넣기를 다시 읽어 보니 일부 사진만 보낸 좌표였다.
struct PlacePartlyChangedError: Error {}

/// 시트에 보이는 글.
extension BatchTarget {
    var title: String {
        switch action {
        case .favorite: "즐겨찾기"
        case .move: "\(photos.count.photoCountText) 옮기기"
        case .tags: "\(photos.count.photoCountText) 태그"
        case .day: "\(photos.count.photoCountText) 날짜 바꾸기"
        case .days: "\(photos.count.photoCountText) 날짜 맞추기"
        case .shift: "\(photos.count.photoCountText) 시간 밀기"
        case .trash: "휴지통으로 보내기"
        case .restore: "복구"
        case .liveVideo(false): "라이브 끄기"
        case .liveVideo(true): "라이브 다시 켜기"
        case .place(let place): place.sourceId == nil ? "장소 넣기" : "장소 빌려 오기"
        }
    }

    /// 고른 사진이 모두 바뀌고 RAW와 JPEG 짝도 없는지. 그러면 버튼의 장 수가 곧 확인이라 `detail`을 따로 보이지 않아도 된다.
    var isPlainChange: Bool {
        let count = changingPhotos.count
        return count > 0 && count == photos.count && count == changingPhotos.bundleGroups.count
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
            // 그리드와 정리 화면의 줄은 짝을 한 칸으로 보여줘서, 장 수에 든 짝을 따로 알린다.
            let pairs = count - changingPhotos.bundleGroups.count
            let paired = pairs > 0 ? ". 그중 \(pairs.photoCountText)은 함께 보관한 RAW와 JPEG 짝이에요" : ""
            guard count < photos.count else { return "\(target)을 \(folder.name) 폴더로 옮겨요\(paired)" }
            return "\(target) 중 \(count.photoCountText)을 \(folder.name) 폴더로 옮겨요\(paired). "
                + "\((photos.count - count).photoCountText)은 이미 그 폴더에 있어요"
        case .tags(let adding, let removing):
            if count == 0 { return "\(target)은 이미 고른 태그대로예요" }
            let rest = count < photos.count ? " \((photos.count - count).photoCountText)은 이미 그대로예요" : ""
            let scope = count < photos.count ? "\(target) 중 \(count.photoCountText)" : target
            let lists = [("붙이기", adding), ("떼기", removing)].filter { !$0.1.isEmpty }
                .map { "\($0.0): \($0.1.map(\.name).joined(separator: ", "))" }
            return (["\(scope)의 태그를 바꿔요.\(rest)"] + lists).joined(separator: "\n")
        case .day(let day):
            let dayText = DayText.dotted(day.gmtDay)
            if count == 0 { return "\(target)은 이미 \(dayText)에 찍은 사진이에요" }
            guard count < photos.count else { return "\(target)을 \(dayText.withDirection) 바꿔요. 시각은 사진마다 그대로예요" }
            return "\(target) 중 \(count.photoCountText)을 \(dayText.withDirection) 바꿔요. 시각은 사진마다 그대로예요. "
                + "\((photos.count - count).photoCountText)은 이미 그 날짜예요"
        case .days:
            if count == 0 { return "\(target)은 이미 추천한 날이거나 날짜를 고친 사진이에요" }
            guard count < photos.count else { return "\(target)을 사진마다 추천한 날로 바꿔요. 시각은 사진마다 그대로예요" }
            return "\(target) 중 \(count.photoCountText)을 사진마다 추천한 날로 바꿔요. 시각은 사진마다 그대로예요. "
                + "\((photos.count - count).photoCountText)은 이미 추천한 날이거나 날짜를 고친 사진이에요"
        case .shift(let minutes):
            return "\(target)을 \(minutes.signedTimeText) 밀어요. 사진 사이의 간격과 순서는 그대로예요"
        case .trash:
            guard !keptGroups.isEmpty else { return "\(target)을 휴지통으로 보내요. 30일이 지나면 원본까지 완전히 지워져요" }
            return trashDetail(count: count)
        case .restore:
            return "\(target)을 원래 있던 폴더로 되돌려요"
        case .liveVideo(let isOn):
            let scope = count < photos.count ? "\(target) 중 \(count.photoCountText)" : target
            if count == 0 { return "\(target)은 이미 라이브가 \(isOn ? "켜져" : "꺼져") 있어요" }
            return isOn
                ? "\(scope)의 짧은 영상을 다시 켜요"
                : "\(scope)의 짧은 영상만 꺼요. 사진은 그대로 남아요. 30일 안에는 다시 켤 수 있고, 그 뒤에는 영상이 지워져요"
        case .place(let place):
            if count == 0 { return "\(target)은 이미 위치가 있어요" }
            let scope = count < photos.count ? "\(target) 중 위치 없는 \(count.photoCountText)" : target
            let what = if place.placeDetail == nil {
                "고른 위치를 넣어요. 주소가 없는 곳이라 장소 이름은 비워 둬요"
            } else if let clock = place.clock {
                "같은 날 \(clock)에 찍은 사진의 장소(\(place.title))를 넣어요"
            } else {
                "\(place.sourceId == nil ? "고른" : "같은 날 사진의") 장소(\(place.title))를 넣어요"
            }
            return "\(scope)에 \(what). 파일의 위치 정보는 그대로예요"
        }
    }

    /// 비슷한 사진 묶음에서 지울 때. 사진은 그리드의 칸으로 세고, 칸에 함께 보관한 RAW와 JPEG 짝은 따로 알린다.
    /// 남길 사진까지 고른 묶음은 남는 사진이 없다는 것을 따로 적는다. 체크 하나로 묶음이 통째로 사라지기 때문이다.
    private func trashDetail(count: Int) -> String {
        let cells = changingPhotos.bundleGroups.count
        let paired = count > cells ? " 함께 찍은 RAW와 JPEG 짝 \((count - cells).photoCountText)도 같이 보내요." : ""
        let whole = keptGroups.filter { $0.keptPhotoId == nil }
        let keeping = keptGroups.count - whole.count
        let shown = keptGroups.reduce(0) { $0 + $1.shownCount }
        let lead: String
        if keptGroups.count == 1 {
            lead = whole.isEmpty
                ? "비슷한 사진 \(shown.photoCountText) 중 \(cells.photoCountText)을 휴지통으로 보내고 \((shown - cells).photoCountText)을 남겨요."
                : "비슷한 사진 \(shown.photoCountText)을 남길 사진까지 모두 휴지통으로 보내요. 이 묶음에 남는 사진이 없어요."
        } else {
            let wholeText = whole.isEmpty ? ""
                : " 남길 사진까지 고른 묶음 \(whole.count.countText)개는 남는 사진 없이 모두 지워요."
            let keepText = keeping == 0 ? "" : " 나머지 묶음 \(keeping.countText)개는 남길 사진을 남겨요."
            lead = "비슷한 사진 묶음 \(keptGroups.count.countText)개에서 \(cells.photoCountText)을 휴지통으로 보내요.\(wholeText)\(keepText)"
        }
        return "\(lead)\(paired) 30일이 지나면 원본까지 완전히 지워져요"
    }

    var confirmTitle: String {
        let countText = changingPhotos.count.photoCountText
        return switch action {
        case .favorite(true): "\(countText) 즐겨찾기에 넣기"
        case .favorite(false): "\(countText) 즐겨찾기에서 빼기"
        case .move: "\(countText) 옮기기"
        case .tags: "\(countText) 태그 바꾸기"
        case .day: "\(countText) 날짜 바꾸기"
        case .days: "\(countText) 날짜 맞추기"
        case .shift: "\(countText) 시간 밀기"
        case .trash: "\(countText) 휴지통으로 보내기"
        case .restore: "\(countText) 복구하기"
        case .liveVideo(false): "\(countText) 라이브 끄기"
        case .liveVideo(true): "\(countText) 라이브 다시 켜기"
        case .place: "\(countText) 이 장소 넣기"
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
        case .tags where isDone: "고른 사진의 태그가 이미 모두 고른 대로예요"
        case .tags: "그 사이에 태그가 달라져서 아무것도 바꾸지 않았어요. 다시 확인해 주세요"
        case .day where isDone: "고른 사진이 모두 이미 그 날짜예요"
        case .days where isDone: "고른 사진이 모두 이미 추천한 날이거나 날짜를 고친 사진이에요"
        case .shift(let minutes) where photos.values(of: \.takenAt)
            == confirmed.photos.values(of: \.takenAt).mapValues({ $0.shifted(byMinutes: minutes) }):
            .alreadyShifted(byMinutes: minutes)
        case .day, .days, .shift: "그 사이에 사진의 시각이 달라져서 아무것도 바꾸지 않았어요. 다시 확인해 주세요"
        case .liveVideo(false) where isDone: "고른 사진의 라이브가 모두 이미 꺼져 있어요"
        // 끈 표시가 없어졌는데 영상도 없으면, 그사이에 30일이 지나 영상이 지워진 것이다.
        case .liveVideo(true) where isDone: photos.contains(where: \.hasLiveVideo) ? "고른 사진의 라이브가 이미 켜져 있어요" : .liveVideoErased
        case .liveVideo: "그 사이에 라이브가 달라져서 아무것도 바꾸지 않았어요. 다시 확인해 주세요"
        case .place where isDone: "고른 사진에 이미 위치가 있어요"
        case .place: "그 사이에 위치가 생긴 사진이 있어서 아무것도 바꾸지 않았어요. 다시 확인해 주세요"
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

    /// 끈 지 30일이 넘어 서버가 영상을 지웠다. 다시 시도해도 같다.
    static let liveVideoErased = "영상이 이미 지워졌어요. 다시 켤 수 없어요"

    /// 앞에서 응답을 받지 못한 밀기가 저장되어 있어 멈췄을 때의 글.
    static func alreadyShifted(byMinutes minutes: Int) -> String {
        "앞에서 누른 \(minutes.signedTimeText)이 이미 저장되어 있어 더 밀지 않았어요"
    }
}

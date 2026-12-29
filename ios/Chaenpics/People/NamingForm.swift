import Foundation
import Observation

/// 이름을 적고 저장하는 순서. 이미 있는 이름이면 같은 사람인지 묻고, 같은 사람이라고 고른 다음에만 합친다.
@MainActor @Observable
final class NamingForm {
    enum Step: Hashable {
        case editing
        /// 이 이름을 쓰는 사람이 있어, 같은 사람인지 묻는 중.
        case asking(Tag)
        /// 바뀌는 사진의 장 수를 보여주고 확인을 기다리는 중.
        case confirming(PersonName)
        /// 확인한 얼굴이나 사람이 그 사이에 달라져 이 시트에서는 저장할 수 없다.
        case outdated
    }

    typealias Store = (_ name: PersonName, _ changeId: PhotoChange.ID) async throws -> Void

    let subject: NamingSubject
    var name: String {
        didSet { saving.clearError() }
    }
    private(set) var step = Step.editing
    let saving = ConfirmedSave(
        failureMessage: "저장하지 못했어요. 다시 시도해 주세요", purgingMessage: "완전히 지우는 중인 사진이 있어 저장할 수 없어요"
    )
    /// 저장됐는지 모르는 채로 다시 누를 수 있어, 같은 요청은 같은 id로 보낸다.
    /// 고른 얼굴이 달라지면 다른 요청이라 새 id다. 같은 id로 다른 얼굴을 보내면 앞의 저장으로 여겨질 수 있다.
    private var changeIds: [ChangeKey: PhotoChange.ID] = [:]

    /// 서버가 받았는지 모르는 채로 실패한 얼굴 요청. 있으면 이 요청만 같은 id로 다시 보낸다(`retry`).
    /// 얼굴이나 이름을 바꾼 새 요청을 보내면, 앞의 요청이 저장됐을 때 고르지 않은 얼굴까지 이름이 붙은 채로 남는다.
    /// 얼굴이 없는 요청(이름 바꾸기, 반려동물, 합치기)은 바꾼 이름으로 다시 보내도 고르지 않은 얼굴이 없어 남기지 않는다.
    /// 서버가 분명히 답했을 때만 지운다. 보내기 전에 멈춘 실패로는 앞의 요청이 저장됐는지 여전히 모른다.
    private(set) var unanswered: Request?

    /// 답을 모르는 요청과 다른 요청을 막았을 때의 글.
    static let unansweredMessage = "앞의 저장이 됐는지 아직 몰라요. 먼저 다시 시도해 주세요"
    static let reloadFailedMessage = "다시 불러오지 못했어요"

    /// 저장은 됐는데 그사이 그 사람이 합쳐져 여기서 보여줄 수 없다. 다시 읽어도 이 시트에서는 할 일이 없어 알림을 남긴다.
    private var isSavedButMerged = false

    fileprivate struct ChangeKey: Hashable {
        let name: PersonName
        let faces: Set<Face.ID>
    }

    struct Request {
        let name: PersonName
        let faces: Set<Face.ID>
        /// 확인받은 장 수. "사진 3장 다시 시도"로 보인다.
        let confirmedCount: Int
        fileprivate let send: () async throws -> Void
        fileprivate var key: ChangeKey { ChangeKey(name: name, faces: faces) }
    }

    init(subject: NamingSubject, name: String = "") {
        self.subject = subject
        self.name = name
    }

    var canSubmit: Bool { saving.isReady && !Folder.normalizedName(name).isEmpty }

    /// 적은 이름으로 다음 단계에 간다. 사진이 바뀌지 않는 일이라 확인할 것이 없으면 바로 저장할 이름을 준다.
    func submit(among tags: [Tag]) -> PersonName? {
        guard step == .editing, canSubmit else { return nil }
        saving.clearError()
        if let taken = tags.takenPerson(name: name, kind: subject.kind, excluding: subject.personId) {
            step = .asking(taken)
            return nil
        }
        let newName = PersonName.new(Folder.normalizedName(name))
        guard case .face = subject else { return newName }
        step = .confirming(newName)
        return nil
    }

    /// 닮은 사람으로 물은 사람에 "맞아요"를 눌렀거나, "기존 인물" 목록에서 사람을 골랐다.
    /// 이름을 적은 것처럼 같은 사람인지 다시 묻지 않고, 장 수를 확인받는 단계로 간다.
    /// 저장은 이미 있는 이름을 고른 것과 같은 길(`PersonName.existing`)이라, 묶음의 얼굴과 사진에만 그 사람의 이름이 붙는다.
    func chooseExisting(_ tag: Tag) {
        guard step == .editing, case .face = subject, tag.kind == .person else { return }
        saving.clearError()
        name = tag.name
        step = .confirming(.existing(tag.id))
    }

    func confirmSamePerson() {
        guard case .asking(let tag) = step else { return }
        saving.clearError()
        step = .confirming(.existing(tag.id))
    }

    /// 번호를 붙인 이름을 채워 준다. 그대로 저장하거나 고쳐 쓴다.
    func chooseDifferentPerson(among tags: [Tag]) {
        guard case .asking = step else { return }
        name = tags.numberedPersonName(from: name, kind: subject.kind, excluding: subject.personId)
        step = .editing
    }

    /// `faces`는 이번에 이름을 붙이는 얼굴이다. 얼굴이 아닌 것은 비워 둔다.
    /// 답을 모르는 요청이 남아 있으면 그 요청과 같을 때만 보낸다. 다르면 보내지 않고 그 까닭을 알린다.
    func save(
        _ name: PersonName, faces: Set<Face.ID> = [], confirmedCount: Int = 0, with store: @escaping Store
    ) async -> Bool {
        let key = ChangeKey(name: name, faces: faces)
        if let unanswered, unanswered.key != key {
            saving.explain(Self.unansweredMessage)
            return false
        }
        let changeId = changeIds[key] ?? UUID().uuidString.lowercased()
        changeIds[key] = changeId
        return await send(Request(name: name, faces: faces, confirmedCount: confirmedCount) { try await store(name, changeId) })
    }

    /// 답을 모르는 요청을 같은 id로 다시 보낸다.
    func retry() async -> Bool {
        guard let unanswered else { return false }
        return await send(unanswered)
    }

    private func send(_ request: Request) async -> Bool {
        var thrown: (any Error)?
        let isSaved = await saving.save({
            do { try await request.send() } catch { thrown = error; throw error }
        }, changedMessage: changedMessage)
        if isSaved {
            unanswered = nil
        } else if let thrown {
            // 서버가 분명히 거절한 실패(없는 사진, 잘못된 요청, 다른 요청에 쓴 id)는 저장되지 않은 것이라 잠그지 않는다.
            if saving.isUnanswered, !request.faces.isEmpty, !Self.wasRefused(thrown) {
                unanswered = request
            } else if Self.reachedServer(thrown) {
                unanswered = nil
            }
        }
        return isSaved
    }

    /// 서버가 답한 거절인지(`PeopleModel.wasRefused`와 같은 판단). 이 요청은 저장되지 않았다.
    private static func wasRefused(_ error: any Error) -> Bool { error is PhotoRepositoryError }

    /// 서버에 닿아 답을 받은 실패인지. 보내기 전에 멈춘 것(남은 변경, 새로 읽기, 먼저 저장할 태그, 장 수 다시 세기)은 아니다.
    private static func reachedServer(_ error: any Error) -> Bool {
        switch error {
        case is UnsavedTagsError, is PersonCountChangedError: false
        default: ConfirmedSave.mayHaveReached(error)
        }
    }

    /// 거절된 뒤 다시 읽었다. 닫고 다시 확인하라는 글을 지우고 다시 고를 수 있게 한다.
    func reloadedAfterOutdated() {
        guard step == .outdated, !isSavedButMerged else { return }
        saving.clearError()
        step = .editing
    }

    /// 거절된 뒤 다시 읽지 못했다. 보이는 값이 거절된 그대로라 고르게 두지 않는다.
    func reloadFailed() {
        guard step == .outdated, !isSavedButMerged else { return }
        saving.explain(Self.reloadFailedMessage)
    }

    private func changedMessage(_ error: any Error) -> String? {
        switch error {
        case PhotoRepositoryError.tagNameTaken(let tag):
            step = .asking(tag)
            return "그사이에 같은 이름이 생겼어요"
        case PhotoRepositoryError.tagNameTooLong:
            step = .editing
            return "이름은 100자까지 쓸 수 있어요"
        case PhotoRepositoryError.facesChanged, PhotoRepositoryError.confirmationRequired, PhotoRepositoryError.tagNotFound,
             PhotoRepositoryError.alreadyUndone:
            step = .outdated
            return "그사이에 사진이나 이름이 달라져서 저장하지 않았어요. 닫고 다시 확인해 주세요"
        case PhotoRepositoryError.savedButPersonMerged:
            step = .outdated
            isSavedButMerged = true
            return "저장했어요. 그사이에 그 사람이 다른 사람과 합쳐져서 여기서는 보여줄 수 없어요. 닫고 인물 탭에서 확인해 주세요"
        case is UnsavedTagsError:
            return "아직 저장하지 못한 태그가 있어요. 태그를 먼저 저장해야 해서 이름은 바꾸지 않았어요. 다시 시도해 주세요"
        case is PersonCountChangedError:
            return "저장하지 못했던 태그를 저장해서 사진의 장 수가 달라졌어요. 장 수를 다시 확인해 주세요"
        default: return nil
        }
    }
}

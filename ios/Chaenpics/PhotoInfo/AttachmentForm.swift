import Foundation
import Observation

/// 시트에서 쓰는 중인 메모나 링크.
protocol AttachmentDraft: Equatable {
    associatedtype Item: PhotoAttachment

    static var kind: RemovedAttachment.Kind { get }
    init(_ item: Item?)
    var isEmpty: Bool { get }
    /// 저장할 수 없는 이유.
    var problem: String? { get }
    var content: Item.Content { get }
    /// 저장소가 이 내용을 거절한 이유. 다른 에러면 nil이다.
    static func message(for error: PhotoRepositoryError) -> String?
}

/// 메모나 링크 하나를 더하고 고치고 지우는 순서. 저장하지 못하면 쓴 글을 그대로 둔다.
@MainActor @Observable
final class AttachmentForm<Draft: AttachmentDraft> {
    typealias Item = Draft.Item
    /// 저장한 뒤에 같은 사진이나 하루에 딸린 것 전부를 준다.
    typealias Store = (AttachmentEdit<Item>, PhotoChange.ID) async throws -> [Item]
    /// 받아 둔 목록에서 같은 사진이나 하루에 딸린 것 전부. 서버에 묻지 않는다.
    typealias Current = () async throws -> [Item]

    var draft: Draft {
        didSet { if draft != oldValue, !isPurging { errorMessage = nil } }
    }
    private(set) var isSaving = false
    private(set) var errorMessage: String?
    /// 완전히 지우는 중인 사진이라 다시 시도해도 바꿀 수 없다.
    private(set) var isPurging = false
    /// 고치는 대상. 새로 쓰는 중이면 nil이다.
    private(set) var itemId: Item.ID?

    /// 답을 받지 못해 저장됐는지 모르는 요청. 같은 id로 다시 보내면 두 번 저장되지 않는다.
    private var unanswered: (edit: AttachmentEdit<Item>, changeId: PhotoChange.ID)?
    /// 답을 받지 못한 채 저장으로 넘어간 지우기. 다시 지울 때 같은 id로 보내야 되돌릴 수 있다.
    private var unansweredRemoval: (edit: AttachmentEdit<Item>, changeId: PhotoChange.ID)?
    /// 시트가 내려가는 동안에도 버튼이 눌린다. 또 저장하면 같은 글이 두 개 생긴다.
    private var isDone = false
    /// 저장돼 있는 글. 대상이 없어졌으면 빈 글이다.
    private var initial: Draft
    /// 폼을 만들 때 정해지고 바뀌지 않는다. 쓰는 동안 뒤의 화면이 다른 사진이나 날로 넘어가도 처음 고른 곳에 저장한다.
    private let owner: AttachmentOwner
    private let knownIds: Set<Item.ID>
    /// 고치는 대상의 저장돼 있던 값. 받아 둔 목록이 그 뒤에 다른 값을 받았으면 덮지 않는다.
    private var seen: Item?
    private let current: Current?

    /// `items`는 지금 같은 사진이나 하루에 딸린 것 전부.
    /// `current`가 있으면 고치기 전에 대상의 값이 시트를 연 뒤에 바뀌었는지 본다.
    init(_ item: Item?, of owner: AttachmentOwner, among items: [Item], current: Current? = nil) {
        let draft = Draft(item)
        self.draft = draft
        initial = draft
        itemId = item?.id
        self.owner = owner
        knownIds = Set(items.map(\.id))
        seen = item
        self.current = current
    }

    private var name: String { Draft.kind.name }
    private var isReady: Bool { !isSaving && !isDone && !isPurging }

    /// 처음 글로 되돌려 놓았어도, 앞에 보낸 글이 저장됐을 수 있으면 다시 저장할 수 있다.
    var canSave: Bool { isReady && !draft.isEmpty && (draft != initial || isUncertain) }
    var canRemove: Bool { isReady && itemId != nil }
    /// 닫으면 사라지는 글이 있는지.
    var hasUnsavedText: Bool { !isDone && !draft.isEmpty && draft != initial }
    /// 저장됐는지 모르는 채로 닫으면 화면이 저장된 값과 다를 수 있다.
    var isUncertain: Bool { unanswered != nil }

    /// 저장했으면 true.
    func save(with store: Store) async -> Bool {
        guard canSave else { return false }
        if let problem = draft.problem {
            errorMessage = problem
            return false
        }
        let content = draft.content
        return await run(failure: "\(name)를 저장하지 못했어요. 쓴 글은 그대로 있어요") {
            try await settleUnanswered(before: content, with: store)
            try await checkUnchanged(content)
            do {
                _ = try await send(edit(to: content), with: store)
            } catch let outdated as LibraryOutdated where outdated.rereadsQuietly && current != nil {
                // 켠 직후 받아 둔 목록을 보던 동안 보낸 쓰기다. 받기가 끝나 목록이 새 값이 됐다. 이 대상이 그대로면 보낸다.
                try await checkUnchanged(content)
                _ = try await send(edit(to: content), with: store)
            }
        }
    }

    /// 지웠으면 true. 되돌리기는 시트를 연 화면에 나온다.
    func remove(with store: Store) async -> Bool {
        guard canRemove, let itemId else { return false }
        return await run(failure: "\(name)를 지우지 못했어요. 다시 시도해 주세요") {
            _ = try await send(.remove(itemId), with: store)
        }
    }

    /// 시트를 연 뒤 다른 곳에서 대상을 고쳤으면 보내지 않는다. 한 번 알린 뒤 다시 저장하면 쓴 글로 바꾼다.
    /// 답을 받지 못한 요청을 다시 보내는 중이면 견주지 않는다. 받아 둔 값이 그 요청의 결과일 수 있다.
    private func checkUnchanged(_ content: Item.Content) async throws {
        guard let current, unanswered == nil, case .update(let id, _) = edit(to: content),
              let now = try await current().first(where: { $0.id == id }), now != seen else { return }
        seen = now
        throw AttachmentChangedElsewhere()
    }

    private func edit(to content: Item.Content) -> AttachmentEdit<Item> {
        itemId.map { .update($0, content) } ?? .add(owner, content)
    }

    /// 답을 받지 못한 뒤에 글을 또 고쳤으면, 앞 요청을 그대로 다시 보내 저장됐는지부터 확인한다.
    /// 고친 글을 새 요청으로 바로 보내면, 앞의 글이 저장돼 있었을 때 메모가 두 개가 된다.
    private func settleUnanswered(before content: Item.Content, with store: Store) async throws {
        guard let edit = unanswered?.edit, edit != self.edit(to: content) else { return }
        switch edit {
        case .add(_, let sent):
            // 서버는 새로 생긴 것의 id를 따로 알려주지 않는다.
            let made = try await send(edit, with: store).filter { !knownIds.contains($0.id) && $0.isMade(from: sent) }
            // 다른 기기가 더한 것과 구별되지 않으면 새로 더한다. 남은 것은 지울 수 있지만 덮어쓴 것은 찾을 수 없다.
            itemId = made.count == 1 ? made[0].id : nil
            seen = made.count == 1 ? made[0] : nil
        case .update(let id, _):
            seen = try await send(edit, with: store).first { $0.id == id }
        case .remove:
            // 다시 보내면 마음을 바꿔 남기려는 글을 지운다. 이미 지워졌으면 저장할 때 알게 된다.
            unansweredRemoval = unanswered
            unanswered = nil
        }
    }

    private func send(_ edit: AttachmentEdit<Item>, with store: Store) async throws -> [Item] {
        let sent = [unanswered, unansweredRemoval].compactMap(\.self).first { $0.edit == edit }
        let changeId = sent?.changeId ?? PhotoChange.newId()
        unanswered = (edit, changeId)
        do {
            let items = try await store(edit, changeId)
            unanswered = nil
            return items
        } catch let error as PhotoRepositoryError {
            // 저장소가 거절했으면 저장되지 않은 것이다.
            unanswered = nil
            throw error
        } catch let error as LibraryOutdated {
            // 보내기 전에 멈췄다(`HTTPLibrarySync.confirmCurrent`).
            unanswered = nil
            throw error
        }
    }

    private func run(failure: String, _ work: () async throws -> Void) async -> Bool {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            try await work()
            isDone = true
            return true
        } catch PhotoRepositoryError.photoPurging {
            isPurging = true
            errorMessage = "완전히 지우는 중인 사진이라 \(name)를 바꿀 수 없어요"
        } catch is AttachmentChangedElsewhere {
            errorMessage = "다른 곳에서 고친 \(name)예요. 다시 저장하면 쓴 글로 바꿔요"
        } catch let outdated as LibraryOutdated {
            errorMessage = ConfirmedSave.reason(for: outdated)
        } catch PhotoRepositoryError.memoNotFound, PhotoRepositoryError.linkNotFound {
            itemId = nil
            initial = Draft(nil)
            errorMessage = "다른 곳에서 지운 \(name)예요. 다시 저장하면 새 \(name)로 남아요"
        } catch {
            errorMessage = (error as? PhotoRepositoryError).flatMap { Draft.message(for: $0) } ?? failure
        }
        return false
    }
}

/// 시트를 연 뒤 다른 곳에서 대상을 고쳤다. 아무것도 보내지 않았다.
struct AttachmentChangedElsewhere: Error {}

struct MemoDraft: AttachmentDraft {
    static let kind = RemovedAttachment.Kind.memo

    var text: String

    init(_ memo: Memo?) { text = memo?.body ?? "" }

    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var content: String { text }

    var problem: String? {
        let length = text.utf16.count
        return length > Memo.maxLength ? "\(Self.tooLong). 지금은 \(length.countText)자예요" : nil
    }

    static func message(for error: PhotoRepositoryError) -> String? {
        error == .memoTooLong ? tooLong : nil
    }

    private static let tooLong = "메모는 \(Memo.maxLength.countText)자까지 쓸 수 있어요"
}

struct LinkDraft: AttachmentDraft {
    static let kind = RemovedAttachment.Kind.link

    var address: String
    var label: String
    private let original: PhotoLink?

    init(_ link: PhotoLink?) {
        original = link
        address = link?.url.absoluteString ?? ""
        label = link?.label ?? ""
    }

    private var trimmedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedLabel: String { label.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 라벨만 써도 쓰던 글이다. 저장을 누르면 주소가 필요하다고 알린다.
    var isEmpty: Bool { trimmedAddress.isEmpty && trimmedLabel.isEmpty }

    var content: LinkContent {
        // 라벨만 고칠 때는 저장돼 있던 앱 이름을 그대로 둔다.
        let app = trimmedAddress == original?.url.absoluteString ? original?.app : URL(webAddress: trimmedAddress)?.myAppName
        return LinkContent(address: trimmedAddress, label: trimmedLabel.isEmpty ? nil : trimmedLabel, app: app)
    }

    var problem: String? {
        if trimmedAddress.utf16.count > PhotoLink.maxAddressLength {
            return "주소는 \(PhotoLink.maxAddressLength.countText)자까지 쓸 수 있어요"
        }
        if URL(webAddress: trimmedAddress) == nil { return Self.invalidAddress }
        if trimmedLabel.utf16.count > PhotoLink.maxLabelLength {
            return "라벨은 \(PhotoLink.maxLabelLength.countText)자까지 쓸 수 있어요"
        }
        return nil
    }

    static func message(for error: PhotoRepositoryError) -> String? {
        error == .linkURLInvalid ? invalidAddress : nil
    }

    private static let invalidAddress = "http://나 https://로 시작하는 주소만 넣을 수 있어요. 아이디나 비밀번호가 든 주소는 넣을 수 없어요"
}

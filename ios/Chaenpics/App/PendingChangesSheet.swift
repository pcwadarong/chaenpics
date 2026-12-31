import Observation
import SwiftUI

/// 보내지 못한 변경을 하나씩 다시 보내거나 버리는 순서. 버리기는 장 수를 보여주고 확인받은 뒤에 하고, 시트를 닫기 전까지 되살릴 수 있다.
@MainActor @Observable
final class PendingChangesForm {
    let model: ServerStatusModel
    private(set) var isWorking = false
    /// 버릴지 확인을 기다리는 변경.
    private(set) var confirmingDiscard: PhotoChange.ID?
    /// 방금 버린 변경. 되살리기 버튼이 쓴다.
    private(set) var discarded: DiscardedChange?
    private(set) var message: String?

    init(model: ServerStatusModel) {
        self.model = model
    }

    /// 서버에 이미 들어간 변경은 목록에서 먼저 뺀다. 서버에 닿지 못하면 남은 그대로 보인다.
    func load() async {
        isWorking = true
        defer { isWorking = false }
        try? await model.connection.dropApplied()
        await model.refresh()
    }

    func resend(_ changeId: PhotoChange.ID) async {
        await work {
            do {
                try await model.connection.resend(changeId)
            } catch {
                // 보내 봤으면 그 쓰기가 저장됐을 수 있어 버린 변경은 되살릴 수 없다(`keep`). 버리기를 다시 연다.
                if Self.wasSent(error) { discarded = nil }
                throw error
            }
            discarded = nil
            model.didResend()
            message = "보냈어요"
        } failed: { Self.resendFailure($0) }
    }

    /// 보내기 전에 막힌 오류가 아니다.
    private static func wasSent(_ error: any Error) -> Bool {
        switch error {
        case PhotoRepositoryError.pendingChangeNotSent, is PendingChangesUnreadable, is PendingChangesServerUnconfirmed,
             is PendingChangesServerMarkerBroken: false
        default: true
        }
    }

    /// 다시 확인한다. 남은 변경을 읽을 때마다 어느 서버의 것인지 다시 확인한다(`PendingChangeStore.claim`).
    func recheck() async {
        await work {} failed: { _ in "" }
    }

    func askDiscard(_ changeId: PhotoChange.ID) {
        guard !isWorking, discarded == nil else { return }
        message = nil
        confirmingDiscard = changeId
    }

    func cancelDiscard() { confirmingDiscard = nil }

    func discard() async {
        guard let changeId = confirmingDiscard else { return }
        confirmingDiscard = nil
        await work {
            discarded = try await model.connection.discard(changeId)
        } failed: { _ in "버리지 못했어요. 다시 시도해 주세요" }
    }

    func undoDiscard() async {
        guard let discarded else { return }
        await work {
            try await model.connection.keep(discarded)
            self.discarded = nil
        } failed: { error in
            if error is DiscardedChangeOutdated {
                self.discarded = nil
                return "버린 뒤에 다른 변경을 보내서 되살리지 않았어요. 필요하면 화면에서 다시 바꿔 주세요"
            }
            return "되살리지 못했어요. 다시 시도해 주세요"
        }
    }

    func setAside(_ fileName: String) async {
        await work {
            try await model.connection.setAsideUnreadable(fileName: fileName)
        } failed: { _ in "치우지 못했어요. 다시 시도해 주세요" }
    }

    func setAsideBrokenServerMarker() async {
        await work {
            try await model.connection.setAsideBrokenServerMarker()
        } failed: { _ in "치우지 못했어요. 다시 시도해 주세요" }
    }

    private func work(_ run: () async throws -> Void, failed: (any Error) -> String) async {
        guard !isWorking else { return }
        isWorking = true
        message = nil
        defer { isWorking = false }
        do {
            try await run()
        } catch {
            message = failed(error)
        }
        await model.refresh()
    }

    /// 무엇을 하면 되는지 말한다. 서버가 4xx로 거절했을 때만 파일이 지워져 그 변경은 목록에서 빠진다.
    /// 그 밖의 실패(파일 저장, 목록 받기)는 파일이 남으므로 남았다고 말한다.
    static func resendFailure(_ error: any Error) -> String {
        switch error {
        case PhotoRepositoryError.pendingChangeNotSent:
            "같은 사진에 먼저 남은 변경이 있어요. 위의 것을 먼저 보내거나 버려 주세요"
        case is PendingChangesUnreadable:
            "읽지 못한 변경 파일을 먼저 치워 주세요"
        case is PendingChangesServerUnconfirmed:
            "남은 변경이 어느 서버의 것인지 확인하지 못했어요. 위의 '다시 확인'을 눌러 주세요"
        case is PendingChangesServerMarkerBroken:
            "남은 변경이 어느 서버의 것인지 적어 둔 표시가 깨졌어요. 위에서 치워 주세요"
        // 앞에 선 프록시가 HTML로 답하면 본문을 읽지 못해 `invalidResponse`다. 상태로 보고 파일이 남았다고 말한다(`ChangeSender.keptStatuses`).
        case APIError.server(let status, _) where ChangeSender.keptStatuses.contains(status),
             APIError.invalidResponse(let status) where ChangeSender.keptStatuses.contains(status):
            "서버가 지금은 받지 않아요. 잠시 뒤에 다시 보내 주세요"
        case let error where error.isUnreachable:
            "서버에 닿지 못했어요. 연결을 확인하고 다시 보내 주세요"
        // 다른 곳에서 고친 편집을 저절로 덮지 않는다(docs/PHOTO_EDIT.md 5절). 서버가 거절해 파일은 이미 지워졌다.
        case PhotoRepositoryError.editConflict:
            "다른 곳에서 이 사진을 고쳐서 보내지 않았어요. 필요하면 사진을 열어 다시 편집해 주세요"
        // 메모, 링크를 고치는 동안 다른 곳에서 먼저 고쳤다. 옛 글로 덮지 않는다. 보내지 않고 파일은 남겼다(`ChangeSender.resendNow`).
        case is AttachmentChangedElsewhere:
            "다른 곳에서 먼저 고쳐서 보내지 않았어요. 쓴 글은 목록에 남겨 뒀어요"
        case is AttachmentRemovedElsewhere:
            "다른 곳에서 지워서 보내지 않았어요. 쓴 글은 목록에 남겨 뒀어요"
        case is LocationAddedElsewhere:
            "다른 곳에서 위치가 생긴 사진이 있어서 보내지 않았어요. 목록에 남겨 뒀어요"
        case is PhotoGoneElsewhere:
            "완전히 지워진 사진이 있어서 보내지 않았어요. 목록에 남겨 뒀어요"
        case PhotoRepositoryError.editNotSupported:
            "서버를 새 버전으로 올려야 편집을 저장할 수 있어요. 목록에서 뺐어요"
        case is PhotoRepositoryError, APIError.server, APIError.invalidResponse:
            "서버가 이 변경을 받지 않아 목록에서 뺐어요. 바뀐 것은 없어요. 필요하면 화면에서 다시 바꿔 주세요"
        default:
            "보내지 못했어요. 변경은 목록에 그대로 있어요. 잠시 뒤에 다시 보내 주세요"
        }
    }
}

struct PendingChangesSheet: View {
    @State private var form: PendingChangesForm

    init(model: ServerStatusModel) {
        _form = State(initialValue: PendingChangesForm(model: model))
    }

    var body: some View {
        SheetScaffold(title: "보내지 못한 변경") {
            Text("답을 받지 못해 저장됐는지 모르는 변경이에요. 다시 보내도 서버에서 두 번 바뀌지 않아요. 버리면 보내지 않고, 서버에 이미 들어갔으면 그대로 남아요")
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Colors.pencil)
            if let count = form.model.state.brokenServerMarker {
                brokenServerMarkerRow(count)
            } else if form.model.state.isServerUnconfirmed {
                serverUnconfirmedRow
            } else if let fileName = form.model.state.unreadableFile {
                unreadableRow(fileName)
            }
            ForEach(form.model.state.unsent, id: \.changeId) { change in
                row(change)
            }
            if form.model.state.unsent.isEmpty, !form.model.state.isBlocked, !form.isWorking {
                Text("남은 변경이 없어요")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.ink)
            }
            if form.discarded != nil {
                UndoRow(message: "변경을 버렸어요", title: "되살리기", spokenTitle: "버린 변경 되살리기", isDisabled: form.isWorking) {
                    Task { await form.undoDiscard() }
                }
                .card()
            }
            if let message = form.message { ErrorText(message).id(message) }
        }
        .task { await form.load() }
    }

    private func row(_ change: PendingChange) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(change.summary)
                    .font(Theme.Fonts.body.weight(.bold))
                    .foregroundStyle(Theme.Colors.ink)
                Spacer(minLength: 8)
                Text(Self.metaText(change))
                    .font(Theme.Fonts.meta())
                    .foregroundStyle(Theme.Colors.pencil)
            }
            // 다른 곳에서 먼저 고쳐 보내지 않은 글도 남는다. 버리기 전에 길게 눌러 복사할 수 있게 한다.
            if let text = change.writtenText {
                Text(text)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.ink)
                    .textSelection(.enabled)
            }
            if form.confirmingDiscard == change.changeId {
                Text(Self.discardQuestion(change))
                    .font(Theme.Fonts.label)
                    .foregroundStyle(Theme.Colors.ink)
                AdaptiveStack(spacing: 8) {
                    Button("취소") { form.cancelDiscard() }
                        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
                    Button("버리기") { Task { await form.discard() } }
                        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .destructive))
                }
            } else {
                AdaptiveStack(spacing: 8) {
                    // 되살리기가 하나만 남는다. 그동안 다른 것을 버리면 앞의 것을 되살릴 수 없다.
                    Button("버리기") { form.askDiscard(change.changeId) }
                        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
                        .disabled(form.discarded != nil)
                    Button(form.isWorking ? "보내는 중" : "다시 보내기") { Task { await form.resend(change.changeId) } }
                        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .primary))
                }
                .disabled(form.isWorking)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    /// 치울 파일이 없는 막힘. 주소 파일이나 폴더를 읽지 못한 것이라 다시 읽어 본다.
    private var serverUnconfirmedRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("남은 변경이 어느 서버의 것인지 확인하지 못해 모든 저장을 멈췄어요. 다른 서버의 변경을 이 서버로 보내지 않으려는 거예요. 다시 확인해도 그대로면 앱을 다시 켜 주세요")
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Colors.ink)
            Button("다시 확인") { Task { await form.recheck() } }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
                .disabled(form.isWorking)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    /// 다시 읽어도 안 풀리는 막힘. 남은 변경은 어느 서버의 것인지 몰라 보내지 않고 함께 옆에 둔다.
    private func brokenServerMarkerRow(_ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Self.brokenServerMarkerText(count))
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Colors.ink)
            Button("치우기") { Task { await form.setAsideBrokenServerMarker() } }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
                .disabled(form.isWorking)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    static func brokenServerMarkerText(_ count: Int) -> String {
        let head = "남은 변경이 어느 서버의 것인지 적어 둔 표시가 깨져 모든 저장을 멈췄어요. 치우면 다시 저장할 수 있어요"
        guard count > 0 else { return head }
        return "\(head). 남은 변경 \(count.countText)개는 다른 서버의 것일 수 있어 보내지 않고 옆에 둬요. 지우지는 않아요"
    }

    private func unreadableRow(_ fileName: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("읽지 못한 변경 파일이 있어 모든 저장을 멈췄어요. 어느 사진의 변경인지 몰라 다시 보낼 수 없어요. 치우면 다시 저장할 수 있고, 파일은 지우지 않고 옆에 둬요")
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Colors.ink)
            Button("치우기") { Task { await form.setAside(fileName) } }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
                .disabled(form.isWorking)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    static func discardQuestion(_ change: PendingChange) -> String {
        let count = change.photoCount
        let target = count > 0 ? "사진 \(count.photoCountText)의 " : ""
        return "\(target)\(change.summary) 변경을 보내지 않고 버릴까요?"
    }

    /// 바뀌는 사진 수와 남긴 때. "3장 · 12.22 14:05"
    static func metaText(_ change: PendingChange) -> String {
        let time = savedText(change.savedAt)
        return change.photoCount > 0 ? "\(change.photoCount.photoCountText) · \(time)" : time
    }

    /// 남긴 때. 이 폰의 시각으로 "12.22 14:05".
    static func savedText(_ date: Date) -> String {
        date.formatted(
            Date.VerbatimFormatStyle(
                format: "\(month: .twoDigits).\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                timeZone: .current, calendar: Calendar(identifier: .gregorian)
            )
        )
    }
}

extension PendingChange {
    /// 바뀌는 사진 수. 순서를 정하려고 함께 둔 얼굴(`face:`), 사람(`person:`), 비슷한 사진 묶음(`similar:`)은 세지 않는다.
    var photoCount: Int {
        photoIds.filter { !$0.hasPrefix("face:") && !$0.hasPrefix("person:") && !$0.hasPrefix("similar:") }.count
    }

    /// 무엇을 바꾸는 변경인지. 모르는 요청이면 "사진 바꾸기"다.
    var summary: String {
        let parts = path.split(separator: "/").map(String.init)
        switch (method, parts.first, parts.count) {
        case (.post, "photos", 2) where parts[1] == "trash": return "휴지통으로 보내기"
        case (.post, "photos", 2) where parts[1] == "restore": return "휴지통에서 꺼내기"
        case (.post, "photos", 2) where parts[1] == "live-off": return "라이브 끄기"
        case (.post, "photos", 2) where parts[1] == "live-on": return "라이브 다시 켜기"
        case (.patch, "photos", 1): return Self.photoEditSummary(body)
        case (.patch, "photo-tags", 1): return "태그 붙이고 떼기"
        case (.post, "temporary-tags", 2): return "임시 태그 지우기"
        case (.post, "memos", 1): return "메모 더하기"
        case (.patch, "memos", 2): return "메모 고치기"
        case (.post, "memos", 3): return "메모 지우기"
        case (.post, "links", 1): return "링크 더하기"
        case (.patch, "links", 2): return "링크 고치기"
        case (.post, "links", 3): return "링크 지우기"
        case (.post, "faces", 2) where parts[1] == "unname": return "얼굴에서 이름 떼기"
        case (.post, "faces", 2): return "얼굴에 이름 붙이기"
        case (.post, "people", 3): return "인물 합치기"
        case (.post, "similar-groups", 2) where parts[1] == "manual": return "비슷한 사진 묶기"
        case (.post, "similar-groups", 4): return "묶음에서 한 장 빼기"
        case (.patch, "similar-groups", 2): return Self.similarEditSummary(body)
        default: return "사진 바꾸기"
        }
    }

    /// 메모, 링크를 더하거나 고치는 변경이면 폰에서 쓴 글. 링크는 이름이 있으면 이름과 주소를 두 줄로 둔다. 다른 변경이면 nil이다.
    var writtenText: String? {
        guard method == .post || method == .patch,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        let parts = path.split(separator: "/")
        guard parts.count == (method == .post ? 1 : 2) else { return nil }
        switch parts.first {
        case "memos":
            return (json["body"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        case "links":
            guard let url = json["url"] as? String, !url.isEmpty else { return nil }
            let label = (json["label"] as? String) ?? ""
            return label.isEmpty ? url : "\(label)\n\(url)"
        default:
            return nil
        }
    }

    private static func similarEditSummary(_ body: Data) -> String {
        let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        return json?["stacked"] as? Bool == false ? "묶음 풀기" : "묶음 대표 바꾸기"
    }

    private static func photoEditSummary(_ body: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let items = json["photos"] as? [[String: Any]] else { return "사진 정보 바꾸기" }
        let keys = Set(items.flatMap { ($0["set"] as? [String: Any])?.keys.map { $0 } ?? [] })
        if keys.contains("location_override") {
            // 장소 빌려 오기는 위치와 두 장소 이름을 모두 값으로 보낸다(`BorrowedPlace.edits`). 다른 모양이면 넓은 이름을 쓴다.
            let isBorrow = items.allSatisfy { item in
                guard let set = item["set"] as? [String: Any] else { return false }
                return Set(set.keys) == ["location_override", "place_name", "place_detail"]
                    && set["location_override"] is [String: Any] && set["place_name"] is String && set["place_detail"] is String
            }
            return isBorrow ? "장소 빌려 오기" : "위치 바꾸기"
        }
        guard keys.count == 1, let key = keys.first else { return "사진 정보 바꾸기" }
        switch key {
        case "favorite": return "즐겨찾기 바꾸기"
        case "folder_id": return "폴더 옮기기"
        case "taken_at_override": return "찍은 날짜 바꾸기"
        case "place_detail": return "장소 이름 바꾸기"
        case "edit_json": return "사진 편집"
        default: return "사진 정보 바꾸기"
        }
    }
}

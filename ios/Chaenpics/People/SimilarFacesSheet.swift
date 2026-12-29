import SwiftUI

/// 이름 붙은 사람의 연결 보기에서 여는 "닮은 얼굴". 닮은 이름 없는 얼굴을 얼굴 하나에 한 칸으로 모두 펼쳐, 골라서 그 사람에게 한 번에 넣는다.
/// 같은 묶음의 얼굴은 이어서 놓고 묶음은 가까운 순서다(`People.recommendations`). 칸의 크게 보기로 얼굴이 나온 사진을 원본으로 본다(`FaceViewer`).
///
/// 저절로 이름을 붙이지 않는다. 아래 버튼이 고른 얼굴이 나온 사진의 장 수를 말해("사진 3장에 엄마 이름 붙이기") 누르는 것이
/// 장 수 확인이고(소유자 결정 2026-12-29), 넣은 뒤 되돌리기 알림이 뜬다. 고르는 화면과 확인하는 화면을 나누지 않는다.
/// 고르지 않은 얼굴은 아니라고 적지 않는다. 사용자가 고른 얼굴에 "아니에요"를 눌렀을 때만 적는다(`NameSuggestionRejections`).
struct SimilarFacesSheet: View {
    let person: Tag
    let model: PeopleModel
    let repository: any PhotoRepository

    @State private var picks: SimilarFacePicks
    /// 이름 붙이기의 저장 상태. 저장됐는지 모르는 채로 다시 누르면 같은 얼굴은 같은 요청으로 보낸다(`NamingForm.save`).
    @State private var form = NamingForm(subject: .face(UnknownFace(members: [])))
    /// 버튼의 장 수가 사용자가 본 수가 아닐 수 있는 동안 버튼을 끈다.
    @State private var lock = SimilarNamingLock()
    @Environment(\.dismiss) private var dismiss

    init(person: Tag, model: PeopleModel, repository: any PhotoRepository) {
        self.person = person
        self.model = model
        self.repository = repository
        let shown = model.remeasuringCount > 0 ? [] : model.loader.value?.recommendations(for: person.id) ?? []
        _picks = State(initialValue: SimilarFacePicks(shown))
    }

    private var picked: Set<Face.ID> { picks.picked }

    /// 칸과 크게 보기에서 사용자가 고르거나 뺐다.
    private var userPicked: Binding<Set<Face.ID>> {
        Binding(get: { picks.picked }) { picks.userSet($0) }
    }

    private var recommendations: [FaceRecommendation] { model.loader.value?.recommendations(for: person.id) ?? [] }

    var body: some View {
        let recommendations = recommendations
        list(Shown(recommendations))
            // 저장됐는지 모르는 채로 닫았을 수 있어, 저장된 값을 다시 읽는다.
            .onDisappear { if form.saving.errorMessage != nil { model.reload() } }
            .onChange(of: SyncKey(recommendations: recommendations, isRemeasuring: model.remeasuringCount > 0)) { sync(recommendations) }
            // 앱이 고른 것을 바꾼 뒤 잠깐 기다렸다 버튼을 켠다.
            .task(id: lock.settlesAt) {
                guard let settlesAt = lock.settlesAt else { return }
                try? await Task.sleep(until: settlesAt, clock: .continuous)
                lock.settle(settlesAt)
            }
    }

    private func list(_ shown: Shown) -> some View {
        SheetScaffold(
            title: "닮은 얼굴", subtitle: "\(shown.faceIds.count.countText)개 중 \(picked.intersection(shown.faceIds).count.countText)개 골랐어요",
            // 저장하는 중에 닫으면 답을 보지 못해, 저장됐는지 모르는 채로 남는다.
            isCloseDisabled: form.saving.isSaving
        ) {
            if shown.members.isEmpty {
                // 넣거나 아니라고 한 뒤 새로 닮은 얼굴을 재는 동안은 비었다고 말하지 않는다.
                if model.remeasuringCount > 0 {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Text("더 보여줄 닮은 얼굴이 없어요")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.Colors.pencil)
                }
            }
            FacePicks(
                members: shown.members, picked: userPicked, repository: repository, purpose: "넣을 얼굴",
                photo: { id in model.loader.value?.photo(id) }
            )
            // 답을 모르는 실패 뒤에는 같은 요청만 다시 보내서 얼굴을 바꾸지 못한다.
            .disabled(form.saving.isSaving || form.unanswered != nil)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { actions(shown) }
    }

    /// 보이는 얼굴을 한 번에 센다. 본문과 아래 막대가 같은 값을 쓴다.
    private struct Shown {
        /// 묶음 순서대로 펼친 얼굴.
        let members: [UnknownFace.Member]
        let faceIds: Set<Face.ID>

        init(_ recommendations: [FaceRecommendation]) {
            members = recommendations.flatMap(\.face.members)
            faceIds = Set(members.map(\.id))
        }

        /// 고른 얼굴이 나온 사진의 장 수. 이름을 붙이면 태그가 붙는 장 수와 같다.
        func photoCount(of chosen: Set<Face.ID>) -> Int {
            Set(members.lazy.filter { chosen.contains($0.id) }.map(\.photoId)).count
        }
    }

    private func actions(_ shown: Shown) -> some View {
        let chosen = picked.intersection(shown.faceIds)
        return VStack(spacing: 0) {
            // 시트가 인물 탭의 알림을 가려서 "아니에요"의 되돌리기를 여기에도 둔다.
            // 다른 사람의 "아니에요"를 되돌린 것이면 이 시트의 얼굴이 아니라 고르지 않는다.
            // 답을 모르는 요청만 다시 보내는 동안과 저장하는 동안은 고른 것을 바꾸지 않는다. 버튼의 장 수가 보낼 요청과 달라진다.
            RejectionUndoNotice(model: model) {
                guard $0.tagId == person.id, form.unanswered == nil, !form.saving.isSaving else { return }
                userPicked.wrappedValue.formUnion($0.faceIds)
            }
            actionButtons(chosen, photoCount: shown.photoCount(of: chosen))
        }
    }

    private func actionButtons(_ chosen: Set<Face.ID>, photoCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let errorMessage = form.saving.errorMessage { ErrorText(errorMessage).id(errorMessage) }
            if form.unanswered != nil {
                Button { retry() } label: {
                    Text(form.saving.isSaving ? "저장하는 중" : "사진 \((form.unanswered?.confirmedCount ?? 0).photoCountText) 다시 시도")
                        .frame(maxWidth: .infinity)
                }
                    .buttonStyle(OutlineButtonStyle(
                        height: Theme.Spacing.minTouchTarget, prominence: .selected, typeface: .body(Theme.Fonts.label.weight(.bold))
                    ))
                    .disabled(!form.saving.isReady)
            } else {
                choiceButtons(chosen, photoCount: photoCount)
            }
        }
        .sheetBarStyle()
    }

    private func choiceButtons(_ chosen: Set<Face.ID>, photoCount: Int) -> some View {
        HStack(spacing: 6) {
            Button {
                model.rejectSuggestion(person.id, for: chosen)
                userPicked.wrappedValue.subtract(chosen)
            } label: { Text("아니에요").padding(.horizontal, 6) }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("고른 얼굴은 \(person.name) 아니에요")
                .disabled(!lock.canReject)
            Button { name(chosen, shownCount: photoCount) } label: {
                Text(form.saving.isSaving ? "저장하는 중" : "사진 \(photoCount.photoCountText)에 \(person.name) 이름 붙이기")
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
                .buttonStyle(OutlineButtonStyle(
                    height: Theme.Spacing.minTouchTarget, prominence: .selected, typeface: .body(Theme.Fonts.label.weight(.bold))
                ))
                .disabled(!lock.canName(isRemeasuring: model.remeasuringCount > 0))
        }
        .disabled(chosen.isEmpty || !form.saving.isReady)
    }

    /// 고른 얼굴에 이 사람의 이름을 붙인다. 누른 순간 고른 얼굴로 정해, 저장하는 사이 추천이 바뀌어도 고르지 않은 얼굴에는 붙지 않는다.
    /// 고른 얼굴에 그사이 이름이 붙었으면 넣을 것이 없다.
    /// 버튼의 장 수가 곧 개수 확인이라, 누른 순간의 얼굴이 버튼에 보인 장 수와 다르면 보내지 않는다. 버튼이 새 장 수로 다시 그려진다.
    private func name(_ chosen: Set<Face.ID>, shownCount: Int) {
        guard let face = model.loader.value?.unknownFace(of: chosen), !face.members.isEmpty,
              face.faceIds == chosen, face.photoIds.count == shownCount else { return }
        guard lock.canName(isRemeasuring: model.remeasuringCount > 0) else { return }
        let confirmedCount = face.photoIds.count
        Task {
            let isSaved = await form.save(.existing(person.id), faces: face.faceIds, confirmedCount: confirmedCount) {
                try await model.save(.face(face), as: $0, confirmedCount: confirmedCount, changeId: $1)
            }
            finishSave(isSaved)
        }
    }

    /// 답을 모르는 채로 실패한 요청을 같은 id, 같은 얼굴로 다시 보낸다.
    private func retry() {
        Task { finishSave(await form.retry()) }
    }

    /// 저장했으면 닫는다. 그사이 얼굴이나 이름이 달라져 거절됐으면 다시 읽고, 읽을 때까지 버튼을 꺼 둔다.
    private func finishSave(_ isSaved: Bool) {
        if isSaved { return dismiss() }
        guard form.step == .outdated else { return }
        Task {
            await lock.reloadAfterOutdated(form) { await Self.reload(model.loader) }
        }
    }

    /// 다시 읽었으면 true. 이 읽기가 뒤의 읽기에 밀렸으면 그 읽기가 끝나기를 기다려 본다.
    /// 끝난 것만으로 치면 밀리거나 취소된 읽기도 읽은 것이 되어, 거절된 그대로의 얼굴로 다시 고르게 된다.
    static func reload(_ loader: Loader<People>) async -> Bool {
        let before = loader.loadedCount
        await loader.load()
        while loader.loadedCount == before, loader.isLoading, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return loader.loadedCount > before
    }

    private func sync(_ recommendations: [FaceRecommendation]) {
        if picks.sync(recommendations, isRemeasuring: model.remeasuringCount > 0) { lock.appChanged(at: .now) }
    }

    /// 다시 재기가 끝나면 그동안 보인 얼굴을 미리 고를지 정한다. 미리 고를 얼굴이 바뀌는 것도 본다.
    private struct SyncKey: Equatable {
        let recommendations: [FaceRecommendation]
        let isRemeasuring: Bool
    }
}

/// 닮은 얼굴 시트에서 고른 얼굴. 앱이 미리 고른 것과 사용자가 고른 것을 나눠, 추천이 바뀌어도 사용자의 선택은 그대로 둔다.
struct SimilarFacePicks: Equatable {
    private(set) var picked: Set<Face.ID>
    /// 미리 고를지 정한 얼굴. 처음 보이는 얼굴만 미리 고르고, 사용자가 뺀 얼굴은 추천이 바뀌어도 다시 고르지 않는다.
    /// 다시 재는 중에 보인 얼굴은 재기가 끝난 뒤에 정한다. 사용자가 누른 얼굴은 바로 정한 것으로 본다.
    private(set) var seen: Set<Face.ID>
    /// 앱이 미리 고른 뒤 사용자가 건드리지 않은 얼굴. 다른 사람과 헷갈리게 되면 뺀다. 사용자가 고른 얼굴은 그대로 둔다.
    private(set) var autoPicked: Set<Face.ID>

    /// 다시 재는 중이면 빈 목록을 넘겨 아무것도 미리 고르지 않는다.
    init(_ shown: [FaceRecommendation]) {
        let prechecked = shown.reduce(into: Set<Face.ID>()) { $0.formUnion($1.prechecked) }
        picked = prechecked
        autoPicked = prechecked
        seen = shown.reduce(into: []) { $0.formUnion($1.face.faceIds) }
    }

    /// 사용자가 고르거나 뺐다. 바뀐 얼굴은 사용자의 선택이라 앱이 다시 고르거나 빼지 않는다.
    mutating func userSet(_ newValue: Set<Face.ID>) {
        let touched = newValue.symmetricDifference(picked)
        autoPicked.subtract(touched)
        seen.formUnion(touched)
        picked = newValue
    }

    /// 넣거나 다시 재서 추천이 바뀌었다. 없어진 얼굴과, 앱이 미리 골랐는데 헷갈리게 된 얼굴은 뺀다.
    /// 처음 보이는 얼굴은 다시 재는 중이 아닐 때만 미리 고른다. 재는 중의 거리는 바뀌기 전 얼굴의 것일 수 있다.
    /// 고른 얼굴이 바뀌었으면 true다. 사용자가 누르지 않았는데 버튼의 장 수가 바뀐다.
    @discardableResult
    mutating func sync(_ recommendations: [FaceRecommendation], isRemeasuring: Bool) -> Bool {
        let before = picked
        let shown = recommendations.reduce(into: Set<Face.ID>()) { $0.formUnion($1.face.faceIds) }
        let prechecked = recommendations.reduce(into: Set<Face.ID>()) { $0.formUnion($1.prechecked) }
        let unclear = autoPicked.subtracting(prechecked)
        picked = picked.intersection(shown).subtracting(unclear)
        autoPicked = autoPicked.intersection(shown).subtracting(unclear)
        if !isRemeasuring {
            let fresh = prechecked.subtracting(seen)
            picked.formUnion(fresh)
            autoPicked.formUnion(fresh)
            seen.formUnion(shown)
        }
        return picked != before
    }
}

/// 닮은 얼굴 시트에서 무엇을 누를 수 있는지. 확인 화면이 없어 버튼의 장 수가 곧 확인이라,
/// 사용자가 본 적 없는 장 수로 눌리지 않게 하는 규칙을 여기에 모은다.
/// - 다시 재는 중: 재기가 끝나면 처음 보인 얼굴이 미리 골라져 장 수가 바뀐다.
/// - 앱이 고른 것을 더하거나 뺀 직후(`settleTime`): 누르러 가는 사이 바뀐 수를 볼 틈을 준다.
/// - 그사이 달라졌다고 거절된 뒤 다시 읽는 중: 그 읽기가 끝날 때까지. 실패하거나 뒤의 읽기에 밀려도 끝나면 푼다.
///   읽는 동안은 "아니에요"도 끈다. 읽은 뒤 바뀔 얼굴을 고른 채로 적을 수 있어서다.
@MainActor @Observable
final class SimilarNamingLock {
    static let settleTime: Duration = .milliseconds(500)

    /// 앱이 고른 것을 바꾼 때. 이 잠금이 풀리기 전에 또 바뀌면 새 값이 된다.
    private(set) var settlesAt: ContinuousClock.Instant?
    private(set) var isReloading = false

    func appChanged(at now: ContinuousClock.Instant) { settlesAt = now + Self.settleTime }

    /// `settleTime`을 기다린 뒤 부른다. 그사이 새로 바뀌었으면 그 잠금은 남긴다.
    func settle(_ settled: ContinuousClock.Instant) {
        if settlesAt == settled { settlesAt = nil }
    }

    /// 거절된 뒤 다시 읽는다. 읽기가 끝나면(실패해도) 풀고, 닫고 다시 확인하라는 글을 지운다.
    /// `reload`는 읽었으면 true다. 읽지 못했으면 보이는 얼굴이 거절된 그대로라 그 까닭을 알린다.
    func reloadAfterOutdated(_ form: NamingForm, reload: () async -> Bool) async {
        isReloading = true
        let isReloaded = await reload()
        isReloading = false
        if isReloaded { form.reloadedAfterOutdated() } else { form.reloadFailed() }
    }

    func canName(isRemeasuring: Bool) -> Bool { !isRemeasuring && settlesAt == nil && !isReloading }
    var canReject: Bool { !isReloading }
}

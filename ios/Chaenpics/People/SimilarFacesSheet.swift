import SwiftUI

/// 이름 붙은 사람의 연결 보기에서 여는 "닮은 얼굴". 닮은 이름 없는 얼굴을 묶음마다 한 칸으로 모아, 골라서 그 사람에게 한 번에 넣는다.
///
/// 저절로 이름을 붙이지 않는다. "이 사람이 맞아요"는 "기존 인물"에서 고른 것과 같이 장 수 확인과 되돌리기를 거친다(`NamingSheet`).
/// 고르지 않은 얼굴은 아니라고 적지 않는다. 사용자가 고른 얼굴에 "아니에요"를 눌렀을 때만 적는다(`NameSuggestionRejections`).
struct SimilarFacesSheet: View {
    private enum Step: Equatable {
        case list
        /// 묶음 하나를 펼쳐 얼굴마다 고른다. 값은 칸의 id(`FaceRecommendation.id`)다.
        case cluster(Face.ID)
        /// 누른 순간 고른 얼굴로 정해 둔다. 그사이 추천이 바뀌어도 고르지 않은 얼굴에는 이름이 붙지 않는다.
        case confirming(UnknownFace)
    }

    let person: Tag
    let model: PeopleModel
    let repository: any PhotoRepository

    @State private var step = Step.list
    @State private var picked: Set<Face.ID>
    /// 미리 고를지 정한 얼굴. 처음 보이는 얼굴만 미리 고르고, 사용자가 뺀 얼굴은 추천이 바뀌어도 다시 고르지 않는다.
    /// 다시 재는 중에 보인 얼굴은 재기가 끝난 뒤에 정한다. 사용자가 누른 얼굴은 바로 정한 것으로 본다.
    @State private var seen: Set<Face.ID>
    /// 앱이 미리 고른 뒤 사용자가 건드리지 않은 얼굴. 다른 사람과 헷갈리게 되면 뺀다. 사용자가 고른 얼굴은 그대로 둔다.
    @State private var autoPicked: Set<Face.ID>

    init(person: Tag, model: PeopleModel, repository: any PhotoRepository) {
        self.person = person
        self.model = model
        self.repository = repository
        let shown = model.remeasuringCount > 0 ? [] : model.loader.value?.recommendations(for: person.id) ?? []
        let prechecked = shown.reduce(into: Set<Face.ID>()) { $0.formUnion($1.prechecked) }
        _picked = State(initialValue: prechecked)
        _autoPicked = State(initialValue: prechecked)
        _seen = State(initialValue: shown.reduce(into: []) { $0.formUnion($1.face.faceIds) })
    }

    /// 사용자가 고르거나 뺐다. 바뀐 얼굴은 사용자의 선택이라 앱이 다시 고르거나 빼지 않는다.
    private var userPicked: Binding<Set<Face.ID>> {
        Binding(get: { picked }) { newValue in
            let touched = newValue.symmetricDifference(picked)
            autoPicked.subtract(touched)
            seen.formUnion(touched)
            picked = newValue
        }
    }

    private var recommendations: [FaceRecommendation] { model.loader.value?.recommendations(for: person.id) ?? [] }

    var body: some View {
        let recommendations = recommendations
        Group {
            switch step {
            case .confirming(let face):
                NamingSheet(
                    subject: .face(face), existing: person, back: .init(name: "닮은 얼굴") { step = .list },
                    model: model, repository: repository
                )
            case .cluster(let id):
                if let shown = recommendations.first(where: { $0.id == id }) {
                    SheetScaffold(title: "얼굴 \(shown.face.members.count.countText)개", back: .init(name: "닮은 얼굴") { step = .list }) {
                        FacePicks(members: shown.face.members, picked: userPicked, repository: repository, purpose: "넣을 얼굴")
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) { actions(recommendations) }
                } else {
                    list(recommendations)
                }
            case .list:
                list(recommendations)
            }
        }
        .onChange(of: SyncKey(recommendations: recommendations, isRemeasuring: model.remeasuringCount > 0)) { sync(recommendations) }
    }

    private func list(_ recommendations: [FaceRecommendation]) -> some View {
        let all = recommendations.reduce(into: Set<Face.ID>()) { $0.formUnion($1.face.faceIds) }
        return SheetScaffold(
            title: "닮은 얼굴", subtitle: "\(all.count.countText)개 중 \(picked.intersection(all).count.countText)개 골랐어요"
        ) {
            if recommendations.isEmpty {
                // 넣거나 아니라고 한 뒤 새로 닮은 얼굴을 재는 동안은 비었다고 말하지 않는다.
                if model.remeasuringCount > 0 {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Text("더 보여줄 닮은 얼굴이 없어요")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.Colors.pencil)
                }
            }
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.photoGrid), count: 4),
                spacing: Theme.Spacing.photoGrid
            ) {
                ForEach(Array(recommendations.enumerated()), id: \.element.id) { index, shown in
                    cell(shown, number: index + 1).frame(height: 80)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { actions(recommendations) }
    }

    /// 묶음 하나. 누르면 묶음의 얼굴을 모두 고르거나 모두 뺀다. 얼굴이 둘 이상이면 왼쪽 아래 수를 눌러 펼친다.
    private func cell(_ shown: FaceRecommendation, number: Int) -> some View {
        let faceIds = shown.face.faceIds
        let pickedCount = picked.intersection(faceIds).count
        let isAll = pickedCount == faceIds.count
        let first = shown.face.members[0]
        return Button {
            if isAll { userPicked.wrappedValue.subtract(faceIds) } else { userPicked.wrappedValue.formUnion(faceIds) }
        } label: {
            ThumbnailView(
                photoId: first.photoId, repository: repository, face: first.box, outlinesFace: true, dimsPhoto: pickedCount == 0
            )
                .overlay(alignment: .topTrailing) { PickMark(isPicked: isAll, isPartial: !isAll && pickedCount > 0).padding(1) }
                .clipped()
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // 펼치는 버튼은 VoiceOver에서 숨기고 같은 일을 칸의 동작으로 둔다. 겹친 버튼에 이름을 달면 같은 칸이 둘로 읽힌다.
        .accessibilityLabel(faceIds.count > 1 ? "얼굴 \(number), \(faceIds.count.countText)개 묶음" : "얼굴 \(number)")
        .accessibilityValue(isAll ? "고름" : pickedCount > 0 ? "\(pickedCount.countText)개 고름" : "뺌")
        .accessibilityHint(isAll ? "넣을 얼굴에서 빼요" : "넣을 얼굴로 골라요")
        .accessibilityAction(named: "펼치기") { if faceIds.count > 1 { step = .cluster(shown.id) } }
        .overlay(alignment: .bottomLeading) {
            if faceIds.count > 1 {
                Button { step = .cluster(shown.id) } label: {
                    MetaBadge(text: faceIds.count.countText)
                        .frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget, alignment: .bottomLeading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
            }
        }
    }

    private func actions(_ recommendations: [FaceRecommendation]) -> some View {
        let all = recommendations.reduce(into: Set<Face.ID>()) { $0.formUnion($1.face.faceIds) }
        let chosen = picked.intersection(all)
        return VStack(spacing: 0) {
            // 시트가 인물 탭의 알림을 가려서 "아니에요"의 되돌리기를 여기에도 둔다.
            // 다른 사람의 "아니에요"를 되돌린 것이면 이 시트의 얼굴이 아니라 고르지 않는다.
            RejectionUndoNotice(model: model) { if $0.tagId == person.id { userPicked.wrappedValue.formUnion($0.faceIds) } }
            actionButtons(chosen)
        }
    }

    private func actionButtons(_ chosen: Set<Face.ID>) -> some View {
        AdaptiveStack(spacing: 6) {
            Button {
                model.rejectSuggestion(person.id, for: chosen)
                userPicked.wrappedValue.subtract(chosen)
                step = .list
            } label: { Text("아니에요").frame(maxWidth: .infinity) }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
                .accessibilityLabel("고른 얼굴은 \(person.name) 아니에요")
            Button {
                // 고른 얼굴에 그사이 이름이 붙었으면 넣을 것이 없다. 추천이 바뀌어 고른 것도 곧 비워진다.
                guard let face = model.loader.value?.unknownFace(of: chosen), !face.members.isEmpty else { return }
                step = .confirming(face)
            } label: { Text("이 사람이 맞아요").frame(maxWidth: .infinity) }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
                .accessibilityLabel("고른 얼굴은 \(person.name) 맞아요")
        }
        .disabled(chosen.isEmpty)
        .sheetBarStyle()
    }

    /// 넣거나 다시 재서 추천이 바뀌었다. 없어진 얼굴과, 앱이 미리 골랐는데 헷갈리게 된 얼굴은 뺀다.
    /// 처음 보이는 얼굴은 다시 재는 중이 아닐 때만 미리 고른다. 재는 중의 거리는 바뀌기 전 얼굴의 것일 수 있다.
    private func sync(_ recommendations: [FaceRecommendation]) {
        let shown = recommendations.reduce(into: Set<Face.ID>()) { $0.formUnion($1.face.faceIds) }
        let prechecked = recommendations.reduce(into: Set<Face.ID>()) { $0.formUnion($1.prechecked) }
        let unclear = autoPicked.subtracting(prechecked)
        picked = picked.intersection(shown).subtracting(unclear)
        autoPicked = autoPicked.intersection(shown).subtracting(unclear)
        guard model.remeasuringCount == 0 else { return }
        let fresh = prechecked.subtracting(seen)
        picked.formUnion(fresh)
        autoPicked.formUnion(fresh)
        seen.formUnion(shown)
    }

    /// 다시 재기가 끝나면 그동안 보인 얼굴을 미리 고를지 정한다. 미리 고를 얼굴이 바뀌는 것도 본다.
    private struct SyncKey: Equatable {
        let recommendations: [FaceRecommendation]
        let isRemeasuring: Bool
    }
}

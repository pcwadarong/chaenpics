import SwiftUI

/// 이름 붙은 사람의 연결 보기에서 여는 "닮은 얼굴". 닮은 이름 없는 얼굴을 얼굴 하나에 한 칸으로 모두 펼쳐, 골라서 그 사람에게 한 번에 넣는다.
/// 같은 묶음의 얼굴은 이어서 놓고 묶음은 가까운 순서다(`People.recommendations`). 칸의 크게 보기로 얼굴이 나온 사진을 원본으로 본다(`FaceViewer`).
///
/// 저절로 이름을 붙이지 않는다. "이 사람이 맞아요"는 "기존 인물"에서 고른 것과 같이 장 수 확인과 되돌리기를 거친다(`NamingSheet`).
/// 고르지 않은 얼굴은 아니라고 적지 않는다. 사용자가 고른 얼굴에 "아니에요"를 눌렀을 때만 적는다(`NameSuggestionRejections`).
struct SimilarFacesSheet: View {
    private enum Step: Equatable {
        case list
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
            case .list:
                list(Shown(recommendations))
            }
        }
        .onChange(of: SyncKey(recommendations: recommendations, isRemeasuring: model.remeasuringCount > 0)) { sync(recommendations) }
    }

    private func list(_ shown: Shown) -> some View {
        SheetScaffold(
            title: "닮은 얼굴", subtitle: "\(shown.faceIds.count.countText)개 중 \(picked.intersection(shown.faceIds).count.countText)개 골랐어요"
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
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { actions(shown.faceIds) }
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
    }

    private func actions(_ all: Set<Face.ID>) -> some View {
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

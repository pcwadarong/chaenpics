import SwiftUI

/// 사진 정보에서 누른 이름 없는 얼굴 하나에 이름을 붙인다. 인물 탭의 "이 얼굴 누구예요?" 카드와 같은 순서다.
/// 닮은 사람이 있으면 먼저 묻고, "기존 인물"과 "새 인물"은 인물 탭과 같은 시트(`ExistingPersonSheet`, `NamingSheet`)로 간다.
///
/// 얼굴은 시트를 연 순간의 얼굴 하나로 정해 둔다. 그사이 사진을 넘기거나 인물을 다시 읽어도 다른 얼굴에는 이름이 붙지 않는다.
/// 그 얼굴에 그사이 서버에서 이름이 붙었으면 저장할 때 서버가 거절한다(`facesChanged`).
/// 얼굴 하나, 사진 한 장이라 고르기 격자는 없고, "사진 1장에 엄마 이름 붙이기"를 누르는 것이 장 수 확인이다.
struct PhotoFaceSheet: View {
    let target: PhotoFace
    let model: PeopleModel
    let repository: any PhotoRepository

    private enum Step: Hashable {
        case choosing
        case existing
        case new
        /// 물은 사람에 "맞아요"를 눌렀다.
        case suggested(Tag)
    }

    @State private var step = Step.choosing

    private static let title = "이 얼굴 누구예요?"

    private var face: UnknownFace {
        UnknownFace(members: [UnknownFace.Member(id: target.id, photoId: target.photoId, box: target.box)])
    }

    private var back: BackButton.Stop { .init(name: Self.title) { step = .choosing } }

    var body: some View {
        switch step {
        case .choosing: choosing
        case .existing:
            ExistingPersonSheet(
                face: face, suggestedId: model.loader.value?.suggestion(for: face)?.id, back: back, model: model, repository: repository
            )
        case .new:
            NamingSheet(subject: .face(face), back: back, model: model, repository: repository)
        case .suggested(let tag):
            NamingSheet(subject: .face(face), suggested: tag, back: back, model: model, repository: repository)
        }
    }

    private var choosing: some View {
        SheetScaffold(title: Self.title) {
            FaceStrip(face: face, repository: repository, photo: { model.loader.value?.photo($0) })
            LoadableContent(loader: model.loader, failureMessage: "인물을 불러오지 못했어요") { people in
                VStack(alignment: .leading, spacing: 10) {
                    if let suggestion = people.suggestion(for: face) {
                        SuggestionQuestion(
                            person: suggestion, repository: repository,
                            accept: { step = .suggested($0) },
                            reject: { model.rejectSuggestion($0, for: face) }
                        )
                    }
                    AdaptiveStack(spacing: 6) {
                        Button { step = .existing } label: { Text("기존 인물").frame(maxWidth: .infinity) }
                            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
                            .disabled(people.namingCandidates().isEmpty)
                        Button { step = .new } label: { Text("새 인물").frame(maxWidth: .infinity) }
                            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
                    }
                }
            }
        }
        // 시트가 탭의 알림을 가려서 "아니에요"의 되돌리기를 여기에도 둔다.
        .safeAreaInset(edge: .bottom, spacing: 0) { RejectionUndoNotice(model: model) }
        .task { await prepare() }
    }

    /// 인물을 아직 읽지 않았으면 읽는다(인물 탭을 한 번도 열지 않았을 때). 받아 둔 목록에서 읽어 서버에 새로 묻지 않는다.
    /// 읽어 둔 것이 있으면 그 뒤 다른 화면에서 바꾼 것을 얹고, 바뀐 얼굴만 다시 재서 닮은 사람을 지금 얼굴로 묻는다.
    private func prepare() async {
        guard model.loader.value != nil else { return await model.loader.load() }
        model.loader.applySavedEdits()
        model.remeasure()
    }
}

import SwiftUI

extension EnvironmentValues {
    /// 폰이 계산해 둔 사진 벡터를 읽는 장부. 앱이 서버를 고른 뒤 넣는다. 없으면 시기 추천이 사람과 장소만 본다.
    @Entry var analysisLedger: AnalysisLedger?
}

/// 날짜 바꾸기 시트의 "이때쯤인가요?". 날짜를 짐작한 사진일 때만 계산하고, 추천이 없으면 아무것도 그리지 않는다.
/// 줄을 누르면 달력만 그 날로 채운다. 저장은 원래 버튼이나 확인 막대가 한다.
struct DateSuggestions: View {
    let targets: [Photo]
    /// 지금 달력의 날. 같은 날인 줄에 고른 표시를 한다.
    let pickedDay: Date
    let isEnabled: Bool
    let repository: any PhotoRepository
    let pick: (Photo) -> Void

    @Environment(\.analysisLedger) private var ledger
    @State private var loader = DateSuggestionLoader()
    @State private var viewing: ViewedFace?

    private var shown: [DateSuggestion] { loader.suggestions(for: targets) }

    var body: some View {
        // 추천이 없어도 비어 있는 이 상자는 남긴다. `Group`이면 안이 빌 때 `.task`를 붙일 곳이 없어 계산이 시작되지 않는다.
        VStack(alignment: .leading, spacing: 6) {
            if !shown.isEmpty {
                Text("이때쯤인가요?")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Colors.pencil)
                    .accessibilityAddTraits(.isHeader)
                ForEach(shown) { suggestion in
                    row(suggestion)
                }
            }
        }
        // 고른 사진이 바뀌면 하던 계산을 멈추고 새로 한다. 시트가 닫혀도 멈춘다.
        .task(id: Key(targets: targets)) { await loader.load(targets, repository: repository, ledger: ledger) }
        .fullScreenCover(item: $viewing) { start in
            FaceViewer(
                members: shown.map { UnknownFace.Member(id: $0.id, photoId: $0.evidence.id, box: nil) },
                start: start.id, picked: nil, repository: repository,
                photo: { id in shown.first { $0.id == id }?.evidence }, purpose: "",
                spokenPosition: { index, count in "사진 \(count.countText)장 중 \(index.countText)번째" },
                spokenItem: { "사진 \($0.countText)" }
            )
        }
        .photoZoomNamespace()
    }

    private func row(_ suggestion: DateSuggestion) -> some View {
        let evidence = suggestion.evidence
        let day = evidence.localDay(of: evidence.takenAt)
        let isPicked = evidence.localClock.gmtDay == pickedDay.gmtDay
        return HStack(spacing: 12) {
            Button { viewing = ViewedFace(id: evidence.id) } label: {
                ThumbnailView(photoId: evidence.id, editJson: evidence.editJson, repository: repository)
                    .frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget)
                    .clipped()
                    .photoZoomSource(suggestion.id)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(DayText.withWeekday(day)) 사진 크게 보기")
            Button { pick(evidence) } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(DayText.withWeekday(day))
                            .font(Theme.Fonts.meta(.large))
                            .foregroundStyle(Theme.Colors.ink)
                        Text(suggestion.reasons.map(\.title).joined(separator: " · "))
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.Colors.pencil)
                    }
                    Spacer(minLength: 0)
                    if isPicked {
                        Image(systemName: "checkmark")
                            .font(Theme.Fonts.label.weight(.semibold))
                            .foregroundStyle(Theme.Colors.ink)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isPicked ? .isSelected : [])
            .disabled(!isEnabled)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .buttonCellFill()
    }

    /// 사진의 날짜가 바뀌면(저장, 다른 기기) 다시 계산한다.
    private struct Key: Hashable {
        let ids: [Photo.ID]
        let dates: [Date?]

        init(targets: [Photo]) {
            ids = targets.map(\.id)
            dates = targets.flatMap { [$0.takenAtOriginal, $0.takenAtOverride] }
        }
    }
}

extension DateSuggestionReason {
    var title: String {
        switch self {
        case .person: "같은 사람"
        case .place: "가까운 장소"
        case .scene: "닮은 장면"
        }
    }
}

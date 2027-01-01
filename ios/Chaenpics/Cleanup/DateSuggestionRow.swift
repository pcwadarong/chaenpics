import SwiftUI

/// 정리 탭 "날짜 추천"의 한 줄. 날짜를 짐작한 사진과 추천의 근거 사진을 나란히 크게 보이고, 아래에 바뀔 날과 까닭을 적는다.
/// 네모를 누르면 고르고, 사진을 누르면 두 장을 넘겨 가며 크게 견준다. 추천이 둘 이상이면 날짜를 눌러 다른 추천을 고른다.
/// 고르기만 하고 날짜는 바꾸지 않는다. 바꾸는 것은 아래 막대의 "날짜 맞추기"와 장 수 확인이다.
struct DateSuggestionRow: View {
    let item: CleanupItem
    /// 지금 고른 추천. `item.dateSuggestions` 가운데 하나다.
    let suggestion: DateSuggestion
    let repository: any PhotoRepository
    let isPicked: Bool
    let toggle: () -> Void
    let choose: @MainActor (DateSuggestion) -> Void
    let open: (Photo) -> Void

    private static let badgeTypeSizes = ...DynamicTypeSize.xxxLarge

    var body: some View {
        let photo = item.photos[0]
        let evidence = suggestion.evidence

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                thumbnail(photo)
                    .overlay { if isPicked { PickedCellRing() } }
                    .overlay(alignment: .topTrailing) {
                        Button(action: toggle) {
                            CheckBox(isOn: isPicked)
                                .padding(6)
                                .frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget, alignment: .topTrailing)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .dynamicTypeSize(Self.badgeTypeSizes)
                    }
                    .overlay(alignment: .bottomLeading) {
                        if item.isRawPair { MetaBadge(text: "RAW").padding(6).dynamicTypeSize(Self.badgeTypeSizes).allowsHitTesting(false) }
                    }
                thumbnail(evidence)
            }
            HStack(spacing: 4) {
                Text("\(DayText.dotted(photo.localDay(of: photo.takenAt))) →")
                    .foregroundStyle(Theme.Colors.pencil)
                dayPicker(evidence)
            }
            .font(Theme.Fonts.meta())
            .lineLimit(1)
            Text(suggestion.reasons.map(\.title).joined(separator: " · "))
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
        }
        // VoiceOver에서는 줄 하나가 한 요소다. 두 번 누르면 고르고, 동작으로 크게 보거나 다른 추천을 고른다.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
        .accessibilityAddTraits(isPicked ? [.isSelected, .isButton] : .isButton)
        .accessibilityHint(isPicked ? "고르기 해제" : "고르기")
        .accessibilityAction(.default, toggle)
        .accessibilityAction(named: "크게 보기") { open(photo) }
        .accessibilityActions {
            ForEach(item.dateSuggestions.filter { $0 != suggestion }) { other in
                Button("\(dayText(other)) 추천 고르기") { choose(other) }
            }
        }
    }

    private func thumbnail(_ photo: Photo) -> some View {
        Button { open(photo) } label: {
            ThumbnailView(photoId: photo.id, editJson: photo.editJson, repository: repository, size: .large, fitsInside: true)
                .aspectRatio(1, contentMode: .fit)
                .background(Theme.Colors.surface)
                .photoZoomSource(photo.id)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    /// 추천이 하나면 날짜만, 여럿이면 눌러 고르는 메뉴다. 고른 것은 메뉴에 체크로 보인다.
    @ViewBuilder
    private func dayPicker(_ evidence: Photo) -> some View {
        if item.dateSuggestions.count > 1 {
            Menu {
                Picker("추천 날짜", selection: Binding(get: { suggestion }, set: choose)) {
                    ForEach(item.dateSuggestions) { option in
                        Text("\(dayText(option)) · \(option.reasons.map(\.title).joined(separator: " · "))").tag(option)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(dayText(suggestion))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(Theme.Fonts.caption)
                }
                .foregroundStyle(Theme.Colors.ink)
                .frame(minHeight: Theme.Spacing.minTouchTarget)
                .contentShape(.rect)
            }
        } else {
            Text(dayText(suggestion))
                .foregroundStyle(Theme.Colors.ink)
                .frame(minHeight: Theme.Spacing.minTouchTarget)
        }
    }

    private func dayText(_ suggestion: DateSuggestion) -> String {
        DayText.withWeekday(suggestion.evidence.localDay(of: suggestion.evidence.takenAt))
    }

    private var spokenLabel: String {
        let photo = item.photos[0]
        let others = item.dateSuggestions.count - 1
        return [
            "\(photo.spokenSummary)", item.isRawPair ? "RAW와 JPEG" : nil,
            "추천 날짜 \(dayText(suggestion))", suggestion.reasons.map(\.title).joined(separator: ", "),
            others > 0 ? "다른 추천 \(others.countText)개" : nil,
        ].compactMap(\.self).joined(separator: ", ")
    }
}

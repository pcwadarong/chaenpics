import SwiftUI

/// 태그를 종류별로 나눠 놓은 칩.
struct TagGroups<Chip: View>: View {
    /// `inChipOrder`로 놓인 태그.
    let tags: [Tag]
    @ViewBuilder let chip: (Tag) -> Chip

    var body: some View {
        let groups = Dictionary(grouping: tags, by: \.kind.chipOrder).sorted { $0.key < $1.key }.map(\.value)

        ForEach(groups, id: \.[0].kind.groupName) { group in
            TagSection(title: group[0].kind.groupName) { TagChips(tags: group, chip: chip) }
        }
    }
}

struct TagSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

struct TagChips<Chip: View>: View {
    let tags: [Tag]
    @ViewBuilder let chip: (Tag) -> Chip

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(tags) { tag in
                chip(tag)
                    // 줄 사이의 간격만큼 줄여, 터치 영역은 겹치지 않고 줄은 덜 벌어지게 한다.
                    .padding(.vertical, -3)
            }
        }
    }
}

import SwiftUI

/// 폴더 나무의 한 줄. 왼쪽 ▾ ▸는 펼치고 접기, 나머지는 고르기다. 고른 줄은 line을 옅게 깔고 굵게 쓴다.
/// 옮기기 시트와 필름 스캔의 넣을 폴더가 같이 쓴다.
struct FolderTreeRow: View {
    let row: FolderTree.Row
    let isPicked: Bool
    var isEnabled = true
    let toggleExpansion: () -> Void
    let pick: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if let isExpanded = row.isExpanded {
                    Button(action: toggleExpansion) {
                        // 글자 ▾ ▸는 작은 삼각형이라 글자 크기를 키워도 5pt쯤으로 보인다.
                        Image(systemName: isExpanded ? "arrowtriangle.down.fill" : "arrowtriangle.right.fill")
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.Colors.pencil)
                            .frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget)
                            .contentShape(.rect)
                            .accessibilityLabel("\(row.folder.name) \(isExpanded ? "접기" : "펼치기")")
                    }
                } else {
                    Color.clear.frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget)
                }
            }
            .padding(.leading, CGFloat(row.depth) * 20)
            Button(action: pick) {
                HStack(spacing: 8) {
                    Text(row.folder.name)
                        .font(Theme.Fonts.body.weight(isPicked ? .bold : .regular))
                        .foregroundStyle(Theme.Colors.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(row.photoCount.countText)
                        .centeredMetaFont(.small)
                        .foregroundStyle(Theme.Colors.pencil)
                }
                .lineLimit(1)
                .padding(.trailing, 12)
                .frame(minHeight: Theme.Spacing.minTouchTarget)
                .contentShape(.rect)
            }
            .disabled(!isEnabled)
            .accessibilityLabel("\(row.folder.name), \(row.photoCount.photoCountText)")
            .accessibilityAddTraits(isPicked ? .isSelected : [])
        }
        .buttonStyle(.plain)
        .background(isPicked ? Theme.Colors.line.opacity(0.5) : Theme.Colors.white)
    }
}

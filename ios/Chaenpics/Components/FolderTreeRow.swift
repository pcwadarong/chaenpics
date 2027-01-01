import SwiftUI

/// 폴더 나무의 한 줄. 왼쪽 ▾ ▸는 펼치고 접기, 나머지는 고르기다. 고른 줄은 옅은 민트를 깔고 굵게 쓰고 체크를 단다.
/// 지금 사진이 있는 폴더는 흐리게 "지금 폴더"로 둔다. 고를 수는 있다(옮기기 시트에서 그 안에 새 폴더를 만드는 자리).
/// 옮기기 시트와 필름 스캔의 넣을 폴더가 같이 쓴다.
struct FolderTreeRow: View {
    let row: FolderTree.Row
    let isPicked: Bool
    var isEnabled = true
    var isCurrent = false
    let toggleExpansion: () -> Void
    let pick: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if let isExpanded = row.isExpanded {
                    Button(action: toggleExpansion) {
                        // 글자 ▾ ▸는 작은 삼각형이라 글자 크기를 키워도 5pt쯤으로 보인다.
                        Image(systemName: isExpanded ? "arrowtriangle.down.fill" : "arrowtriangle.right.fill")
                            .font(Theme.Fonts.label)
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
                        .foregroundStyle(isCurrent ? Theme.Colors.pencil : Theme.Colors.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isCurrent {
                        Text("지금 폴더")
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.Colors.pencil)
                    } else {
                        Text(row.photoCount.countText)
                            .centeredMetaFont(.small)
                            .foregroundStyle(Theme.Colors.pencil)
                    }
                    if isPicked {
                        Image(systemName: "checkmark")
                            .font(Theme.Fonts.label.weight(.bold))
                            .foregroundStyle(Theme.Colors.ink)
                    }
                }
                .lineLimit(1)
                .padding(.trailing, 12)
                .frame(minHeight: Theme.Spacing.minTouchTarget)
                .contentShape(.rect)
            }
            .disabled(!isEnabled)
            .accessibilityLabel("\(row.folder.name), \(isCurrent ? "지금 폴더" : row.photoCount.photoCountText)")
            .accessibilityAddTraits(isPicked ? .isSelected : [])
        }
        .buttonStyle(.plain)
        .background(isPicked ? Theme.Colors.accent.opacity(0.3) : Theme.Colors.surface)
    }
}

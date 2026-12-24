import SwiftUI

/// 시트 안에서 한 단계 더 들어간 화면의 뒤로 버튼(`SheetScaffold`의 `back`). 시트에는 내비게이션 막대가 없어
/// 어디로 돌아가는지 앞 단계 이름을 붙여 보인다. 밀어 넣은 화면은 시스템 뒤로 버튼을 쓴다(`SubScreen`).
struct BackButton: View {
    struct Stop {
        let name: String
        let action: () -> Void
    }

    /// 앞 단계의 이름.
    let destination: String
    let accessibilityLabel: String
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .font(Theme.Fonts.label.weight(.semibold))
                Text(destination)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
        }
        .buttonStyle(OutlineButtonStyle(
            height: Theme.Spacing.minTouchTarget, horizontalPadding: 10, prominence: .plain, typeface: .meta
        ))
    }
}

/// 덮어 연 화면과 시트의 오른쪽 위 닫기 버튼.
struct CloseButton: View {
    var action: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button {
            if let action { action() } else { dismiss() }
        } label: {
            Text("×").accessibilityLabel("닫기")
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .plain, typeface: .body(Theme.Fonts.sheetTitle)))
    }
}

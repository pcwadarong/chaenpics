import SwiftUI

/// 밀어 넣은 화면의 왼쪽 위 뒤로 버튼. 물리 버튼이 없어 어디로 돌아가는지 앞 화면 이름을 붙여 보인다.
/// `earlier`가 있으면 iOS의 뒤로 버튼처럼 길게 눌러 더 앞 화면으로 바로 간다.
struct BackButton: View {
    struct Stop {
        let name: String
        let action: () -> Void
    }

    /// 앞 화면의 이름.
    let destination: String
    let accessibilityLabel: String
    /// 앞 화면보다 더 앞의 화면들. 가까운 것부터.
    var earlier: [Stop] = []

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if earlier.isEmpty {
                Button { dismiss() } label: { label }
            } else {
                Menu {
                    ForEach(Array(earlier.enumerated()), id: \.offset) { _, stop in
                        Button(stop.name, action: stop.action)
                    }
                } label: {
                    label
                } primaryAction: {
                    dismiss()
                }
                .menuStyle(.button)
            }
        }
        .buttonStyle(OutlineButtonStyle(height: 36, horizontalPadding: 10, typeface: .meta))
    }

    private var label: some View {
        HStack(spacing: 4) {
            Image(systemName: "chevron.left")
                .font(Theme.Fonts.label.weight(.semibold))
            Text(destination)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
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
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.sheetTitle)))
    }
}

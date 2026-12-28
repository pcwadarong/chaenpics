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

/// 닫기 아이콘 하나. 앱의 모든 닫기가 SF Symbol `xmark` 하나를 쓰고, VoiceOver는 `title`을 읽는다.
/// 막대(`SubScreen`)의 버튼은 막대가 바탕을 그리므로 이 라벨만 쓰고, 막대가 없는 시트와 알림은 `CloseButton`을 쓴다.
struct CloseIcon: View {
    var title = "닫기"
    /// 줄 안의 작은 닫기(새 폴더 이름 칸)는 줄인다. 시트와 막대의 닫기는 기본값을 쓴다.
    var size: CGFloat = 24

    var body: some View {
        HeaderIcon(title, systemImage: "xmark")
            // 막대의 시스템 버튼이 그리던 크기와 굵기다. 닫기는 어디서나 이 한 곳에서 정해 같게 보인다.
            // `.headerIcon`의 17pt는 검색 같은 다른 아이콘 몫이라 건드리지 않고, 닫기만 아이콘에 직접 준다.
            .font(.system(size: size, weight: .medium))
    }
}

/// 시트와 알림의 닫기 버튼. 44pt `xmark`이고 iOS 26은 유리 동그라미다(`HeaderIconButtonStyle`).
struct CloseButton: View {
    var title = "닫기"
    var action: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button {
            if let action { action() } else { dismiss() }
        } label: {
            CloseIcon(title: title)
        }
        .buttonStyle(.headerIcon)
    }
}

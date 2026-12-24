import SwiftUI

/// 화면 머리의 아이콘 버튼 라벨. 글자 버튼이 머리를 두 줄로 밀어내지 않게 SF Symbol 하나로 두고, VoiceOver는 `title`을 읽는다.
/// 들어간 화면은 내비게이션 막대의 버튼으로, 탭 첫 화면은 `headerIconButton()`을 붙여 같은 모양으로 쓴다.
struct HeaderIcon: View {
    let title: String
    let systemImage: String

    init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        Label(title, systemImage: systemImage)
            .labelStyle(.iconOnly)
    }
}

/// 내비게이션 막대가 없는 탭 첫 화면의 머리 버튼을 막대의 버튼처럼 보이게 한다. iOS 26은 유리 동그라미, 그 아래는 아이콘만 둔다.
struct HeaderIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(Theme.Colors.ink)
            .opacity(isEnabled ? (configuration.isPressed ? 0.5 : 1) : 0.35)
            .frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget)
            .contentShape(.circle)
        if #available(iOS 26, *) {
            label.glassEffect(.regular.interactive(), in: .circle)
        } else {
            label
        }
    }
}

extension ButtonStyle where Self == HeaderIconButtonStyle {
    static var headerIcon: HeaderIconButtonStyle { HeaderIconButtonStyle() }
}

/// 사진을 고르기 시작하고 끝내는 머리 버튼. 고르는 동안에는 같은 자리가 ×(선택 취소)로 바뀐다.
struct SelectToggle: View {
    @Binding var selection: PhotoSelection?

    var body: some View {
        Button {
            selection = selection == nil ? PhotoSelection() : nil
        } label: {
            if selection == nil {
                HeaderIcon("선택", systemImage: "checkmark.circle")
            } else {
                HeaderIcon("선택 취소", systemImage: "xmark")
            }
        }
    }
}

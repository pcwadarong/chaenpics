import SwiftUI

/// 시트에서 저장하지 못한 이유. 글자만 바뀌면 VoiceOver는 알아채지 못해서 나타날 때 읽어 준다.
struct ErrorText: View {
    let message: String

    init(_ message: String) { self.message = message }

    var body: some View {
        Text(message)
            .font(Theme.Fonts.label)
            .foregroundStyle(Theme.Colors.ink)
            .onAppear { AccessibilityNotification.Announcement(message).post() }
    }
}

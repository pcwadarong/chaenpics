import SwiftUI

/// 가로로 놓다가, 글자 크기 설정이 커서 한 줄에 들어가지 않으면 세로로 쌓는다.
struct AdaptiveStack<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
            : AnyLayout(HStackLayout(spacing: spacing))
        layout { content }
    }
}

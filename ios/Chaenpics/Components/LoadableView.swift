import SwiftUI

/// 불러오는 중, 실패, 내용을 나눠 보여준다. 나타날 때마다 다시 읽어 다른 화면에서 바꾼 값을 반영한다.
struct LoadableView<Value: Sendable, Content: View>: View {
    @Binding var state: Loadable<Value>
    let failureMessage: String
    let load: @Sendable () async throws -> Value
    @ViewBuilder let content: (Value) -> Content

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 200)
            case .failed:
                VStack(alignment: .leading, spacing: 12) {
                    Text(failureMessage)
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.Colors.ink)
                    Button("다시 시도") {
                        Task { state = await Loadable(load) }
                    }
                    .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
                }
                .padding(.horizontal, Theme.Spacing.screenMargin)
                .padding(.top, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            case .loaded(let value):
                content(value)
            }
        }
        .task { state = await Loadable(load) }
    }
}

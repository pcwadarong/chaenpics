import SwiftUI

/// 불러오는 중, 실패, 내용을 나눠 보여준다. 나타날 때마다 다시 읽어 다른 화면에서 바꾼 값을 반영한다.
struct LoadableView<Value: Sendable, Content: View>: View {
    let loader: Loader<Value>
    let failureMessage: String
    @ViewBuilder let content: (Value) -> Content

    var body: some View {
        Group {
            switch loader.state {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 200)
            case .failed:
                VStack(alignment: .leading, spacing: 12) {
                    Text(failureMessage)
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.Colors.ink)
                    Button(loader.isLoading ? "불러오는 중" : "다시 시도") {
                        Task { await loader.retry() }
                    }
                    .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
                    .disabled(loader.isLoading)
                }
                .padding(.horizontal, Theme.Spacing.screenMargin)
                .padding(.top, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            case .loaded(let value):
                content(value)
            }
        }
        // 돌아오는 화면이 예전 값으로 한 번 그려지지 않게, 다시 읽기를 기다리지 않고 반영한다.
        .onAppear { loader.applySavedEdits() }
        .onChange(of: loader.savedEditCount) { loader.applySavedEdits() }
        .task { await loader.load() }
    }
}

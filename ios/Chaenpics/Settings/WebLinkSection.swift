import SwiftUI
import UIKit

/// 설정 탭의 "웹에서 보기". 사파리로 열고, 컴퓨터로 보낼 수 있게 주소를 복사하거나 공유한다.
/// 주소 글은 줄을 바꿔 다 보인다(큰 글자에서도 자르지 않는다).
struct WebLinkSection: View {
    let url: URL
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Link(destination: url) {
                OptionRow(title: "웹에서 보기") {
                    Image(systemName: "arrow.up.right")
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.Colors.pencil)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.plain)
            Theme.Colors.divider.frame(height: Theme.Shape.divider)
            Text(url.absoluteString)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            Theme.Colors.divider.frame(height: Theme.Shape.divider)
            HStack(spacing: 0) {
                Button {
                    UIPasteboard.general.string = url.absoluteString
                    copied = true
                } label: {
                    cell(copied ? "복사했어요" : "주소 복사")
                }
                .buttonStyle(.plain)
                Theme.Colors.divider.frame(width: Theme.Shape.divider)
                ShareLink(item: url) {
                    cell("공유")
                }
                .buttonStyle(.plain)
            }
        }
        .card()
    }

    private func cell(_ title: String) -> some View {
        Text(title)
            .font(Theme.Fonts.body)
            .foregroundStyle(Theme.Colors.ink)
            .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget)
            .buttonCellFill()
            .contentShape(.rect)
    }
}

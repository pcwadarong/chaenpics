import SwiftUI

/// 스크롤하는 동안 위에 잠깐 띄우는 날짜와 장소. "2026.10.03 · 서귀포"
/// 그리드가 보이는 맨 위 칸이 바뀔 때만 쓰고, 이 값을 읽는 건 떠 있는 글자뿐이라 스크롤해도 그리드를 다시 그리지 않는다.
@MainActor @Observable
final class GridScrollDate {
    /// 그리드가 아직 화면 맨 위에 닿지 않았으면 nil이다.
    private(set) var text: String?
    private(set) var isScrolling = false
    @ObservationIgnored private var topCellId: PhotoGridCell.ID?
    @ObservationIgnored private var hiding: Task<Void, Never>?
    /// 떠 있는 글자의 위 끝(화면 좌표). 유리 막대 뒤에 가린 줄이 아니라 글자 바로 아래 보이는 줄의 날짜를 읽으려고 둔다.
    @ObservationIgnored var lineY: CGFloat = 0

    /// 손을 뗀 뒤 글자가 남아 있는 시간. 어디까지 왔는지 읽을 만큼만 둔다.
    static let lingering: Duration = .milliseconds(900)

    /// `gridTop`은 그리드 왼쪽 위의 화면 좌표다. 글자가 떠 있는 높이의 칸을 읽는다.
    func follow(gridTop: CGFloat, in sections: [PhotoGridSection], tops: SectionTops) {
        let y = lineY - gridTop
        guard y > 0, let place = tops.nearestCell(to: CGPoint(x: 1, y: y), in: sections) else {
            topCellId = nil
            if text != nil { text = nil }
            return
        }
        let cell = sections[place.section].cells[place.cell]
        guard cell.id != topCellId else { return }
        topCellId = cell.id
        let next = cell.photo.dayAndPlace
        if text != next { text = next }
    }

    func scrolling(_ isScrolling: Bool) {
        hiding?.cancel()
        if isScrolling {
            if !self.isScrolling { self.isScrolling = true }
            return
        }
        hiding = Task { [weak self] in
            try? await Task.sleep(for: Self.lingering)
            guard !Task.isCancelled else { return }
            self?.isScrolling = false
        }
    }
}

extension View {
    /// 스크롤하는 동안 위에 `date`의 글자를 띄운다. iOS 17은 스크롤 중인지 알 수 없어 띄우지 않는다.
    func scrollDate(_ date: GridScrollDate) -> some View {
        modifier(ScrollDateModifier(date: date))
    }
}

private struct ScrollDateModifier: ViewModifier {
    let date: GridScrollDate

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .onScrollPhaseChange { _, phase in date.scrolling(phase.isScrolling) }
                .overlay(alignment: .top) { ScrollDateLabel(date: date) }
        } else {
            content
        }
    }
}

private struct ScrollDateLabel: View {
    let date: GridScrollDate

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isShown = date.isScrolling && date.text != nil
        Text(date.text ?? " ")
            .centeredMetaFont(.small)
            .foregroundStyle(Theme.Colors.Fixed.white)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Theme.Colors.Fixed.ink.opacity(0.85))
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { date.lineY = $0 }
            .padding(.top, 8)
            .opacity(isShown ? 1 : 0)
            .offset(y: isShown || reduceMotion ? 0 : -4)
            .animation(.easeOut(duration: 0.2), value: isShown)
            .allowsHitTesting(false)
            // 스크롤 막대를 끌 때 보는 글자라 VoiceOver는 칸마다 읽는 날짜로 충분하다.
            .accessibilityHidden(true)
    }
}

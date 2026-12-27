import SwiftUI

/// 각도를 맞추는 눈금자. 손가락으로 좌우로 밀면 눈금이 따라오고, 가운데 표시가 가리키는 값이 각도다.
/// 사진 앱처럼 0도 근처에서는 0에 붙고 가벼운 햅틱이 한 번 온다. 두 번 누르면 0으로 돌아간다.
struct AngleRuler: View {
    let angle: Double
    let change: (Double) -> Void

    /// 끌기 시작할 때의 각도.
    @State private var start: Double?
    /// 0에 붙을 때마다 하나씩 는다. 햅틱의 신호다.
    @State private var snaps = 0

    /// 1도의 폭. 45도까지 밀려면 360pt라 한 번 크게 밀면 닿고, 0.1도도 손가락으로 맞출 수 있다.
    private static let pointsPerDegree: CGFloat = 8
    /// 이 안에서는 0에 붙는다. 사진 앱처럼 0을 지나칠 때 살짝 걸린다.
    private static let snapRange = 0.8
    private static let limit = 45.0

    var body: some View {
        VStack(spacing: 6) {
            Text(PhotoEdit.angleText(angle))
                .font(Theme.Fonts.meta(.small))
                .monospacedDigit()
                .foregroundStyle(angle == 0 ? .white : Theme.Colors.accent)
            Canvas { context, size in
                let middle = size.width / 2
                let first = Int((angle - Double(middle / Self.pointsPerDegree)).rounded(.down))
                let last = Int((angle + Double(middle / Self.pointsPerDegree)).rounded(.up))
                for degree in max(first, -Int(Self.limit))...min(last, Int(Self.limit)) {
                    let x = middle + CGFloat(Double(degree) - angle) * Self.pointsPerDegree
                    let isMajor = degree % 5 == 0
                    let height: CGFloat = degree == 0 ? size.height : isMajor ? size.height * 0.6 : size.height * 0.35
                    let rect = CGRect(x: x - 0.5, y: (size.height - height) / 2, width: 1, height: height)
                    context.fill(Path(rect), with: .color(.white.opacity(isMajor ? 0.9 : 0.45)))
                }
            }
            .frame(height: 22)
            .overlay {
                // 가리키는 자리. 눈금 위에 겹쳐 어느 값인지 보인다.
                Rectangle().fill(Theme.Colors.accent).frame(width: 2, height: 30)
            }
            .mask {
                // 양 끝을 흐리게 해 눈금이 끝없이 이어지는 자처럼 보이게 한다.
                LinearGradient(stops: [
                    .init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                    .init(color: .black, location: 0.8), .init(color: .clear, location: 1),
                ], startPoint: .leading, endPoint: .trailing)
            }
        }
        .frame(height: Theme.Spacing.minTouchTarget + 20)
        .contentShape(.rect)
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { value in
                    let start = start ?? angle
                    self.start = start
                    let raw = start - Double(value.translation.width / Self.pointsPerDegree)
                    let next = Self.snapped(raw)
                    if next == 0, angle != 0 { snaps += 1 }
                    if next != angle { change(next) }
                }
                .onEnded { _ in start = nil }
        )
        .simultaneousGesture(TapGesture(count: 2).onEnded { change(0) })
        .sensoryFeedback(.impact(weight: .light), trigger: snaps)
        .accessibilityElement()
        .accessibilityLabel("기울기")
        .accessibilityValue(PhotoEdit.angleText(angle))
        .accessibilityHint("위아래로 쓸어 1도씩 바꿔요")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: change(min(angle.rounded(.down) + 1, Self.limit))
            case .decrement: change(max(angle.rounded(.up) - 1, -Self.limit))
            @unknown default: break
            }
        }
    }

    /// 0.1도로 맞추고 ±45도 안에 둔다. 0 근처는 0에 붙는다.
    static func snapped(_ raw: Double) -> Double {
        if abs(raw) < snapRange { return 0 }
        return min(max((raw * 10).rounded() / 10, -limit), limit)
    }
}

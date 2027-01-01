import SwiftUI

/// 값을 맞추는 눈금자. 손가락으로 좌우로 밀면 눈금이 따라오고, 가운데 표시가 가리키는 값이 지금 값이다.
/// 사진 앱처럼 0 근처에서는 0에 붙고 가벼운 햅틱이 한 번 온다. 두 번 누르면 0으로 돌아간다.
/// 각도(자르기 도구)와 색 보정 항목이 같이 쓴다.
struct EditRuler: View {
    let value: Double
    let scale: Scale
    /// 눈금 위에 보이는 글자. 낭독도 이 글자를 값으로 읽는다.
    let text: String
    let label: String
    let change: (Double) -> Void

    /// 끌기 시작할 때의 값.
    @State private var start: Double?
    /// 0에 붙을 때마다 하나씩 는다. 햅틱의 신호다.
    @State private var snaps = 0

    struct Scale {
        /// 값은 `-limit`~`limit`이다.
        let limit: Double
        /// 값의 단위. 끌어서 나오는 값은 이 단위로 맞춘다.
        let step: Double
        /// 값 1의 폭.
        let pointsPerUnit: CGFloat
        /// 눈금 사이의 값.
        let tick: Int
        /// 긴 눈금 사이의 값.
        let major: Int
        /// 이 안에서는 0에 붙는다. 사진 앱처럼 0을 지나칠 때 살짝 걸린다.
        let snapRange: Double
        /// 낭독에서 위아래로 쓸 때 바뀌는 값.
        let accessibilityStep: Double

        /// 1도가 8pt라 45도까지 360pt로 한 번 크게 밀면 닿고, 0.1도도 손가락으로 맞출 수 있다.
        static let angle = Scale(limit: 45, step: 0.1, pointsPerUnit: 8, tick: 1, major: 5, snapRange: 0.8, accessibilityStep: 1)
        /// 값 1이 3pt라 100까지 300pt다. 0 양옆 2 안은 0에 붙어, 손을 대다 조금 밀린 값이 남지 않는다.
        static let color = Scale(limit: 100, step: 1, pointsPerUnit: 3, tick: 5, major: 25, snapRange: 2, accessibilityStep: 5)

        /// 단위로 맞추고 범위 안에 둔다. 0 근처는 0에 붙는다.
        func snapped(_ raw: Double) -> Double {
            if abs(raw) < snapRange { return 0 }
            return min(max((raw / step).rounded() * step, -limit), limit)
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            Text(text)
                .font(Theme.Fonts.meta(.small))
                .monospacedDigit()
                .foregroundStyle(value == 0 ? .white : Theme.Colors.Fixed.accent)
            Canvas { context, size in
                let middle = size.width / 2
                let tick = Double(scale.tick)
                let reach = Double(middle / scale.pointsPerUnit)
                let first = Int(((value - reach) / tick).rounded(.down))
                let last = Int(((value + reach) / tick).rounded(.up))
                let bound = Int(scale.limit / tick)
                for index in max(first, -bound)...max(min(last, bound), -bound) {
                    let mark = index * scale.tick
                    let x = middle + CGFloat(Double(mark) - value) * scale.pointsPerUnit
                    let isMajor = mark % scale.major == 0
                    let height: CGFloat = mark == 0 ? size.height : isMajor ? size.height * 0.6 : size.height * 0.35
                    let rect = CGRect(x: x - 0.5, y: (size.height - height) / 2, width: 1, height: height)
                    context.fill(Path(rect), with: .color(.white.opacity(isMajor ? 0.9 : 0.45)))
                }
            }
            .frame(height: 22)
            .overlay {
                // 가리키는 자리. 눈금 위에 겹쳐 어느 값인지 보인다.
                Rectangle().fill(Theme.Colors.Fixed.accent).frame(width: 2, height: 30)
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
                .onChanged { drag in
                    let start = start ?? value
                    self.start = start
                    let next = scale.snapped(start - Double(drag.translation.width / scale.pointsPerUnit))
                    if next == 0, value != 0 { snaps += 1 }
                    if next != value { change(next) }
                }
                .onEnded { _ in start = nil }
        )
        .simultaneousGesture(TapGesture(count: 2).onEnded { change(0) })
        .sensoryFeedback(.impact(weight: .light), trigger: snaps)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(text)
        .accessibilityIdentifier("눈금자")
        .accessibilityHint("위아래로 쓸어 바꿔요")
        .accessibilityAdjustableAction { direction in
            let step = scale.accessibilityStep
            switch direction {
            case .increment: change(min(((value + 0.0001) / step).rounded(.down) * step + step, scale.limit))
            case .decrement: change(max(((value - 0.0001) / step).rounded(.up) * step - step, -scale.limit))
            @unknown default: break
            }
        }
    }
}

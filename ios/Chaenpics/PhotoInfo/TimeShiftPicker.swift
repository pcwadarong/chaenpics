import SwiftUI

/// 밀 시간. 방향과 크기를 따로 고른다.
struct TimeShiftAmount: Hashable, Sendable {
    var isLater = true
    var hours = 0
    var minutes = 0

    /// 가장 먼 두 시간대의 차이가 26시간이고, 날짜까지 하루 틀린 시계도 한 번에 맞출 수 있다.
    static let hourRange = 0...48

    /// 더할 시간(분). 이르게 밀면 음수다.
    var total: Int { (isLater ? 1 : -1) * (hours * 60 + minutes) }
}

/// 밀 시간을 고르는 칩과 휠.
struct TimeShiftPicker: View {
    @Binding var amount: TimeShiftAmount

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 6) {
            direction("+ 늦게", spoken: "늦게", isLater: true)
            direction("− 이르게", spoken: "이르게", isLater: false)
        }
        AdaptiveStack(spacing: dynamicTypeSize.isAccessibilitySize ? 6 : 0) {
            wheel("시간", selection: $amount.hours, range: TimeShiftAmount.hourRange)
            wheel("분", selection: $amount.minutes, range: 0...59)
        }
    }

    private func direction(_ title: String, spoken: String, isLater: Bool) -> some View {
        let isSelected = amount.isLater == isLater
        return FilterChip(
            title: title, spokenTitle: spoken, prominence: isSelected ? .selected : .normal, isSelected: isSelected
        ) {
            amount.isLater = isLater
        }
    }

    /// 글자가 커서 시트를 스크롤해야 하면 휠을 쓰지 않는다. 쓸어 올리던 손가락이 휠을 돌려 고른 시간이 모르는 사이에 바뀐다.
    @ViewBuilder
    private func wheel(_ unit: String, selection: Binding<Int>, range: ClosedRange<Int>) -> some View {
        let picker = Picker(unit, selection: selection) {
            ForEach(range, id: \.self) { Text("\($0)\(unit)").tag($0) }
        }
        if dynamicTypeSize.isAccessibilitySize {
            picker
                .pickerStyle(.menu)
                .tint(Theme.Colors.ink)
                .frame(minHeight: Theme.Spacing.minTouchTarget)
                .outlined()
        } else {
            picker.pickerStyle(.wheel)
        }
    }
}

/// 사진 한 장이 찍은 곳의 시계로 몇 시에서 몇 시로 바뀌는지.
struct TimeShiftPreview: View {
    let current: String
    let shifted: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row("지금", current, color: Theme.Colors.pencil)
            row("바꾸면", shifted, color: Theme.Colors.ink)
        }
    }

    private func row(_ label: String, _ time: String, color: Color) -> some View {
        AdaptiveStack(spacing: 8) {
            Text(label)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
            Spacer(minLength: 0)
            Text(time)
                .centeredMetaFont(.large)
                .foregroundStyle(color)
        }
        .accessibilityElement(children: .combine)
    }
}

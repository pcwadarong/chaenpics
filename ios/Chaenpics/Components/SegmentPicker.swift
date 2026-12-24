import SwiftUI

/// 여럿 중 하나를 고르는 iOS 세그먼트(소유자 결정, 2026-12-25).
struct SegmentPicker<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String

    var body: some View {
        Picker(selection: $selection) {
            ForEach(options, id: \.self) { Text(title($0)).tag($0) }
        } label: {
            EmptyView()
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        // 기본 32pt는 손가락이 닿는 44pt보다 작다.
        .controlSize(.large)
    }
}

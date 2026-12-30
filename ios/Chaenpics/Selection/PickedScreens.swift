import SwiftUI

/// 실제로 고른 사진이나 정리 항목이 있는 화면들. 위젯으로 사진을 열지 막을 때만 본다(`PhotoLinkOpener.hasPickedPhotos`).
/// 화면마다 따로 적어, 한 화면이 풀어도 다른 화면의 기록은 남는다.
@MainActor @Observable
final class PickedScreens {
    private(set) var ids: Set<UUID> = []

    var isEmpty: Bool { ids.isEmpty }

    func set(_ id: UUID, hasPicked: Bool) {
        if hasPicked { ids.insert(id) } else { ids.remove(id) }
    }
}

/// 고르는 화면 하나의 기록. 그 화면의 상태가 버려질 때(길에서 빠지거나 다시 만들어질 때) 푼다.
/// 사라질 때(`onDisappear`) 풀면 선택 바의 "날짜별"로 탭을 옮길 때도 풀려, 고른 것이 남았는데 위젯이 막지 않는다.
private final class PickRecord {
    let id = UUID()
    /// 처음 적을 때 채운다. `@State`의 처음 값은 화면 값을 만들 때마다 새로 만들어져 버려지는데, 그때는 비어 있어 아무것도 풀지 않는다.
    var screens: PickedScreens?

    deinit {
        guard let screens else { return }
        let id = id
        Task { @MainActor in screens.set(id, hasPicked: false) }
    }
}

extension View {
    /// 이 화면에 실제로 고른 것이 있는지 적는다. 고른 것이 비거나 화면이 버려질 때만 풀고, 탭을 옮겨 가려질 때는 남긴다.
    func recordsPicks(_ hasPicked: Bool) -> some View {
        modifier(PickRecording(hasPicked: hasPicked))
    }
}

private struct PickRecording: ViewModifier {
    let hasPicked: Bool

    @State private var record = PickRecord()
    @Environment(\.pickedScreens) private var screens

    func body(content: Content) -> some View {
        content.onChange(of: hasPicked, initial: true) {
            guard let screens else { return }
            record.screens = screens
            screens.set(record.id, hasPicked: hasPicked)
        }
    }
}

extension EnvironmentValues {
    /// 앱 화면(`RootView`)이 둔다. 이 화면만 띄운 시험에는 없어 적지 않는다.
    @Entry var pickedScreens: PickedScreens? = nil
}

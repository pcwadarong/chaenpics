import SwiftUI

/// 사진 칸에서 사진 화면으로 들어갈 때 칸이 커지고, 돌아갈 때 보던 사진의 칸으로 작아진다(iOS 18의 확대 전환).
/// 칸과 사진 화면이 같은 이름표를 써야 해서, 탭마다 내비게이션에 이름표를 하나 두고 아래로 내려 준다.
/// 얼굴 크게 보기(`FaceViewer`)도 같은 전환으로 칸에서 열고 닫는다. 얼굴 칸을 둔 자리가 따로 이름표를 둔다.
extension EnvironmentValues {
    @Entry var photoZoomNamespace: Namespace.ID?
}

extension View {
    /// 이 내비게이션에서 여는 사진 화면이 칸에서 커지고 칸으로 돌아가게 한다. 탭의 `NavigationStack`에 단다.
    func photoZoomNamespace() -> some View { modifier(PhotoZoomNamespace()) }

    /// 사진 화면이 커져 나오고 돌아갈 칸.
    func photoZoomSource(_ id: some Hashable) -> some View { modifier(PhotoZoomSource(id: id)) }

    /// 크게 보는 화면을 `id` 칸에서 키워 열고, 닫을 때 그 칸으로 줄인다. 넘겨서 다른 사진을 보면 그 사진의 칸으로 돌아간다.
    func photoZoomDestination(_ id: some Hashable) -> some View { modifier(PhotoZoomDestination(id: id)) }
}

private struct PhotoZoomNamespace: ViewModifier {
    @Namespace private var namespace

    func body(content: Content) -> some View {
        content.environment(\.photoZoomNamespace, namespace)
    }
}

private struct PhotoZoomSource<ID: Hashable>: ViewModifier {
    let id: ID
    @Environment(\.photoZoomNamespace) private var namespace

    func body(content: Content) -> some View {
        if #available(iOS 18, *), let namespace {
            content.matchedTransitionSource(id: id, in: namespace)
        } else {
            content
        }
    }
}

enum PhotoZoomTransition {
    /// 사진 화면을 칸에서 키워 열고 아래로 끌거나 오므려 칸으로 닫는지. iOS 18부터 있고, 움직임 줄이기를 켜면 쓰지 않고 기본 밀기로 연다.
    /// 이때는 닫는 손가락이 없어 뒤로 버튼과 왼쪽 끝 쓸기로 돌아간다.
    static func isActive(namespace: Namespace.ID?, reduceMotion: Bool) -> Bool {
        guard #available(iOS 18, *) else { return false }
        return namespace != nil && !reduceMotion
    }
}

private struct PhotoZoomDestination<ID: Hashable>: ViewModifier {
    let id: ID
    @Environment(\.photoZoomNamespace) private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if #available(iOS 18, *), let namespace, PhotoZoomTransition.isActive(namespace: namespace, reduceMotion: reduceMotion) {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
    }
}

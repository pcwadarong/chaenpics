import SwiftUI
import Testing
import UIKit

/// 앱을 다시 켜지 않고 화면 하나만 띄워, VoiceOver가 읽는 요소로 보고 누른다.
/// 손가락이 닿는지, 넘기거나 스크롤할 때 어떻게 움직이는지는 알 수 없어 UI 테스트에서 본다.
@MainActor
final class HostedScreen {
    let window: UIWindow

    /// `pushed`면 앱에서 밀어 넣은 화면처럼 내비게이션 스택 안에 띄운다. 제목과 막대의 버튼은 스택이 있어야 나온다.
    init(_ view: some View, pushed: Bool = false) throws {
        try Self.enableAccessibility()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.rootViewController = pushed
            ? UIHostingController(rootView: AnyView(NavigationStack { view }))
            : UIHostingController(rootView: AnyView(view))
        window.isHidden = false
    }

    isolated deinit { window.isHidden = true }

    var elements: [NSObject] { window.accessibilityLeaves }

    func element(_ label: String) -> NSObject? { elements.first { $0.accessibilityLabel == label } }

    func exists(_ label: String) -> Bool { element(label) != nil }

    /// 나타날 때까지 기다린다.
    @discardableResult
    func find(_ label: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> NSObject {
        for _ in 0..<500 {
            if let element = element(label) { return element }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("\(label)이 없다: \(elements.compactMap(\.accessibilityLabel))", sourceLocation: sourceLocation)
        throw CancellationError()
    }

    /// 나타날 때까지 기다려 누른다. 확인 메뉴의 버튼이면 `then`을 버튼 동작 바로 뒤, 화면이 다시 그려지기 전에 부른다.
    func tap(
        _ label: String, then: (@MainActor () -> Void)? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        var element = try await find(label, sourceLocation: sourceLocation)
        // 막대가 있는 화면은 접근성 정보가 한 박자 늦게 바뀐다. 막 켜진 버튼을 기다린다.
        for _ in 0..<100 where !element.isEnabled {
            try await Task.sleep(for: .milliseconds(10))
            element = self.element(label) ?? element
        }
        #expect(element.isEnabled, "\(label)을 누를 수 없다", sourceLocation: sourceLocation)
        // #expect 안에서 누르면 매크로가 식을 나눠 다시 불러 두 번 눌릴 수 있어, 먼저 누르고 결과만 본다.
        let isPressed = if let then { press(element, then: then) } else { element.activate() || press(element) }
        #expect(isPressed, "\(label)이 눌리지 않는다", sourceLocation: sourceLocation)
    }

    /// iOS 세그먼트의 칸과 확인 메뉴(`confirmationDialog`)의 버튼은 `accessibilityActivate`에 답하지 않아 손가락이 하는 일을 직접 한다.
    private func press(_ element: NSObject, then: (@MainActor () -> Void)? = nil) -> Bool {
        let control = sequence(first: element as? UIView, next: { $0?.superview }).lazy.compactMap { $0 as? UISegmentedControl }.first
        if let control, let index = (0..<control.numberOfSegments).first(where: { control.titleForSegment(at: $0) == element.accessibilityLabel }) {
            control.selectedSegmentIndex = index
            control.sendActions(for: .valueChanged)
            return true
        }
        if let control {
            Issue.record("세그먼트에서 \(element.accessibilityLabel ?? "")을 찾지 못했다: \((0..<control.numberOfSegments).map { control.titleForSegment(at: $0) ?? "nil" })")
            return false
        }
        guard let alert = Self.presented(from: window.rootViewController) as? UIAlertController,
              let action = alert.actions.first(where: { $0.title == element.accessibilityLabel }),
              let handler = action.value(forKey: "handler") else { return false }
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        let call = unsafeBitCast(handler as AnyObject, to: Handler.self)
        alert.dismiss(animated: false) {
            call(action)
            then?()
        }
        return true
    }

    /// 열린 확인 메뉴를 바깥을 누른 것처럼 닫는다. iOS 26은 취소 버튼을 보이지 않고, 바깥을 누르면 취소 동작을 부른다.
    func cancelDialog(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<500 {
            if let alert = Self.presented(from: window.rootViewController) as? UIAlertController {
                let cancel = try #require(alert.actions.first { $0.style == .cancel }, sourceLocation: sourceLocation)
                let handler = try #require(cancel.value(forKey: "handler"), sourceLocation: sourceLocation)
                typealias Handler = @convention(block) (UIAlertAction) -> Void
                let call = unsafeBitCast(handler as AnyObject, to: Handler.self)
                alert.dismiss(animated: false) { call(cancel) }
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("확인 메뉴가 열리지 않았다", sourceLocation: sourceLocation)
        throw CancellationError()
    }

    private static func presented(from controller: UIViewController?) -> UIViewController? {
        guard let next = controller?.presentedViewController else { return controller }
        return presented(from: next)
    }

    /// 보이는 내비게이션 막대와 아래 막대 안의 요소. 뒤로 버튼의 이름은 앞 화면 제목이라 탭 막대의 "정리" 같은 같은 이름과 섞이지 않게 막대 안에서만 찾는다.
    func barElement(_ label: String) -> NSObject? {
        (window.descendants(UINavigationBar.self).flatMap(\.accessibilityLeaves)
            + window.descendants(where: \.isBottomBar).flatMap(\.accessibilityLeaves))
            .first { $0.accessibilityLabel == label }
    }

    /// 시스템 뒤로 버튼을 눌러 `title` 화면으로 돌아간다.
    func back(to title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<500 {
            for bar in window.descendants(UINavigationBar.self) {
                guard bar.accessibilityLeaves.contains(where: { $0.accessibilityLabel == title }) else { continue }
                // 시스템 뒤로 버튼은 접근성 동작을 받지 않아, 그 버튼이 하는 일(스택에서 한 화면 꺼내기)을 직접 한다.
                let navigation = try #require(bar.delegate as? UINavigationController, sourceLocation: sourceLocation)
                navigation.popViewController(animated: true)
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("\(title)로 가는 뒤로 버튼이 없다", sourceLocation: sourceLocation)
        throw CancellationError()
    }

    /// SwiftUI는 VoiceOver나 UI 테스트가 켜져 있을 때만 접근성 요소를 만든다. 공개되지 않은 함수로 켠다. 앱에는 들어가지 않는다.
    private static func enableAccessibility() throws {
        let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW)
        let function = try #require(dlsym(library, "_AXSSetAutomationEnabled"))
        unsafeBitCast(function, to: (@convention(c) (Int32) -> Void).self)(1)
    }
}

extension NSObject {
    var isEnabled: Bool { !accessibilityTraits.contains(.notEnabled) }
    var isSelected: Bool { accessibilityTraits.contains(.selected) }

    /// VoiceOver처럼 누른다. 내비게이션 막대와 아래 막대의 버튼은 접근성 동작을 받지 않아 버튼 동작을 직접 보낸다.
    @MainActor func activate() -> Bool {
        if accessibilityActivate() { return true }
        guard let control = self as? UIControl,
              sequence(first: control as UIView, next: \.superview).contains(where: { $0 is UINavigationBar || $0.isBottomBar })
        else { return false }
        control.sendActions(for: control.allControlEvents.contains(.primaryActionTriggered) ? .primaryActionTriggered : .touchUpInside)
        return true
    }

    fileprivate var accessibilityLeaves: [NSObject] {
        if accessibilityElementsHidden || (self as? UIView)?.isHidden == true { return [] }
        if isAccessibilityElement { return [self] }
        let elements = (accessibilityElements ?? []).compactMap { $0 as? NSObject }
        let children = elements.isEmpty ? (self as? UIView)?.subviews ?? [] : elements
        return children.flatMap(\.accessibilityLeaves)
    }
}

extension UIView {
    func descendant<Target: UIView>(_ type: Target.Type) -> Target? {
        self as? Target ?? subviews.lazy.compactMap { $0.descendant(type) }.first
    }

    /// 아래 막대(`.bottomBar`). iOS 26은 `UIToolbar` 대신 떠 있는 막대(`FloatingBarContainerView`)에 버튼을 놓는다.
    var isBottomBar: Bool { self is UIToolbar || String(describing: type(of: self)).hasPrefix("FloatingBarContainer") }

    func descendants(where matches: (UIView) -> Bool) -> [UIView] {
        if isHidden { return [] }
        return matches(self) ? [self] : subviews.flatMap { $0.descendants(where: matches) }
    }

    /// 보이는 것만. 숨긴 막대 안의 버튼은 누를 수 없다.
    func descendants<Target: UIView>(_ type: Target.Type) -> [Target] {
        if isHidden { return [] }
        return (self as? Target).map { [$0] } ?? subviews.flatMap { $0.descendants(type) }
    }
}

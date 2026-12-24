import SwiftUI
import Testing
import UIKit

/// 앱을 다시 켜지 않고 화면 하나만 띄워, VoiceOver가 읽는 요소로 보고 누른다.
/// 손가락이 닿는지, 넘기거나 스크롤할 때 어떻게 움직이는지는 알 수 없어 UI 테스트에서 본다.
@MainActor
final class HostedScreen {
    let window: UIWindow

    init(_ view: some View) throws {
        try Self.enableAccessibility()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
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

    /// 나타날 때까지 기다려 누른다.
    func tap(_ label: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let element = try await find(label, sourceLocation: sourceLocation)
        #expect(element.isEnabled, "\(label)을 누를 수 없다", sourceLocation: sourceLocation)
        #expect(element.accessibilityActivate() || press(element), "\(label)이 눌리지 않는다", sourceLocation: sourceLocation)
    }

    /// iOS 세그먼트의 칸과 확인 메뉴(`confirmationDialog`)의 버튼은 `accessibilityActivate`에 답하지 않아 손가락이 하는 일을 직접 한다.
    private func press(_ element: NSObject) -> Bool {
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
        alert.dismiss(animated: false) { call(action) }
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
}

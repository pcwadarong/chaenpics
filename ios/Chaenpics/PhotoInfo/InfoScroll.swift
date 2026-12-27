import SwiftUI
import UIKit

/// 정보가 열린 동안 사진과 정보를 함께 스크롤하는 바깥 `ScrollView`를 다룬다.
/// SwiftUI는 스크롤 위치를 iOS 18부터 읽게 하고 맨 위에서 더 끄는 손가락을 따로 주지 않아, 그 아래의 `UIScrollView`를 찾아 직접 본다.
///
/// - 스크롤은 맨 위(정보의 기본 높이)보다 내려가지 않는다. 그보다 더 끌어 내린 거리는 `pulled`로 알려, 화면이 사진을 키우며 정보를 손가락을
///   따라 내린다. 맨 위에서 튀어 오르면 사진 위로 빈 바탕이 보여 막는다. 정보가 짧으면 위로도 움직이지 않는다.
/// - 손을 떼면 `released`로 스크롤한 거리, 더 내린 거리, 놓을 때의 빠르기를 알린다. 무엇을 할지는 `InfoPanel.release`가 정한다.
@MainActor
final class InfoScroll {
    private weak var scrollView: UIScrollView?
    private var observation: NSKeyValueObservation?
    /// 손가락을 대기 전에 맨 위에서 스크롤한 거리. 손가락이 이보다 더 내려가면 기본 높이 아래로 끄는 것이다.
    private var restingOffset: CGFloat = 0
    private var pull: CGFloat = 0
    fileprivate var pulled: (CGFloat) -> Void = { _ in }
    fileprivate var released: (_ scrolled: CGFloat, _ pulled: CGFloat, _ velocity: CGFloat) -> Void = { _, _, _ in }

    /// 맨 위에서 스크롤한 거리(pt).
    var offset: CGFloat { scrollView.map(Self.offset) ?? 0 }

    /// 맨 위로 바로 옮긴다. 미끄러지던 스크롤도 멈춘다.
    func scrollToTop() {
        guard let scrollView else { return }
        scrollView.setContentOffset(Self.top(of: scrollView), animated: false)
    }

    fileprivate func attach(to scrollView: UIScrollView) {
        guard scrollView !== self.scrollView else { return }
        self.scrollView = scrollView
        scrollView.panGestureRecognizer.addTarget(self, action: #selector(panned(_:)))
        observation = scrollView.observe(\.contentOffset) { [weak self] scrollView, _ in
            MainActor.assumeIsolated { self?.contentOffsetChanged(scrollView) }
        }
    }

    private func contentOffsetChanged(_ scrollView: UIScrollView) {
        let offset = Self.offset(scrollView)
        // 정보가 짧아 더 올라갈 것이 없으면 위로 끌어도 그대로 둔다. 끌기 자체는 받아야 내려서 닫을 수 있다.
        if offset < 0 || (offset > 0 && !Self.canScroll(scrollView)) { return scrollView.contentOffset = Self.top(of: scrollView) }
        if !scrollView.isTracking { restingOffset = offset }
    }

    /// 스크롤 뷰가 먼저 내용을 옮긴 뒤에 불린다(같은 인식기에 나중에 단 동작).
    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        guard let scrollView else { return }
        // 스크롤 뷰 안의 자리는 스크롤할 때마다 바뀌어 창을 기준으로 잰다.
        let moved = pan.translation(in: nil).y
        switch pan.state {
        case .began, .changed:
            let wasPulling = pull > 0
            pull = max(moved - restingOffset, 0)
            guard pull > 0 || wasPulling else { return }
            // 내린 만큼은 사진이 커지며 받으니, 그동안 내용은 맨 위에 둔다.
            if pull > 0, Self.offset(scrollView) != 0 { scrollView.contentOffset = Self.top(of: scrollView) }
            pulled(pull)
        case .ended, .cancelled, .failed:
            let pulled = pull
            pull = 0
            released(Self.offset(scrollView), pulled, -pan.velocity(in: nil).y)
        default: break
        }
    }

    private static func offset(_ scrollView: UIScrollView) -> CGFloat {
        scrollView.contentOffset.y + scrollView.adjustedContentInset.top
    }

    private static func canScroll(_ scrollView: UIScrollView) -> Bool {
        let inset = scrollView.adjustedContentInset
        return scrollView.contentSize.height + inset.top + inset.bottom > scrollView.bounds.height
    }

    private static func top(of scrollView: UIScrollView) -> CGPoint {
        CGPoint(x: scrollView.contentOffset.x, y: -scrollView.adjustedContentInset.top)
    }
}

/// 바깥 `ScrollView`의 내용 안에 두어 그 스크롤 뷰를 `InfoScroll`에 잇는다.
struct InfoScrollAnchor: UIViewRepresentable {
    let scroll: InfoScroll
    /// 기본 높이보다 더 끌어 내린 거리(pt). 다시 올라오면 0이 한 번 온다.
    let pulled: (CGFloat) -> Void
    /// 손을 뗐다. 스크롤한 거리, 기본 높이보다 더 내린 거리, 놓을 때의 빠르기(pt/초, 위로가 +).
    let released: (_ scrolled: CGFloat, _ pulled: CGFloat, _ velocity: CGFloat) -> Void

    func makeUIView(context: Context) -> Anchor { Anchor(scroll: scroll) }

    func updateUIView(_ view: Anchor, context: Context) {
        scroll.pulled = pulled
        scroll.released = released
    }

    final class Anchor: UIView {
        private let scroll: InfoScroll

        init(scroll: InfoScroll) {
            self.scroll = scroll
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("스토리보드를 쓰지 않는다") }

        /// 화면에 들어간 뒤에야 감싼 스크롤 뷰를 찾을 수 있다.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            let enclosing = sequence(first: self as UIView, next: { $0.superview }).lazy.compactMap { $0 as? UIScrollView }.first
            if let enclosing { scroll.attach(to: enclosing) }
        }
    }
}

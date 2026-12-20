import SwiftUI

/// 한 화면씩 좌우로 넘긴다. 보이는 장과 그 앞뒤만 만든다.
///
/// SwiftUI의 두 방법은 쓰지 못한다. `ScrollView`의 `scrollPosition`은 두 번째 장으로 들어오면 첫 번째 장이 보인 채 멈추고,
/// `TabView`의 `page`는 상태 막대까지 채운 화면에서 내용이 31pt 아래로 밀린다.
struct Pager<ID: Hashable, Page: View>: UIViewControllerRepresentable {
    let ids: [ID]
    @Binding var selection: ID
    @ViewBuilder let page: (ID) -> Page

    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        controller.view.backgroundColor = .clear
        controller.setViewControllers([context.coordinator.makePage(selection)], direction: .forward, animated: false)
        return controller
    }

    func updateUIViewController(_ controller: UIPageViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.pager = self
        for case let live as PageController in coordinator.livePages.allObjects { live.rootView = page(live.id) }
        if (controller.viewControllers?.first as? PageController)?.id != selection {
            controller.setViewControllers([coordinator.makePage(selection)], direction: .forward, animated: false)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(pager: self) }

    final class PageController: UIHostingController<Page> {
        let id: ID

        init(id: ID, page: Page) {
            self.id = id
            super.init(rootView: page)
            // 옆 장은 화면 밖에서 만들어져 여백이 다르게 잡힌다. 여백은 바깥 화면이 정한다.
            safeAreaRegions = []
            view.backgroundColor = .clear
        }

        @available(*, unavailable)
        required dynamic init?(coder: NSCoder) { fatalError("스토리보드를 쓰지 않는다") }
    }

    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var pager: Pager
        /// 미리 만들어 둔 옆 장도 바뀐 값으로 다시 그려야 한다.
        let livePages = NSHashTable<UIViewController>.weakObjects()

        init(pager: Pager) { self.pager = pager }

        func makePage(_ id: ID) -> PageController {
            let page = PageController(id: id, page: pager.page(id))
            livePages.add(page)
            return page
        }

        func pageViewController(
            _ controller: UIPageViewController, viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            neighbor(of: viewController, offset: -1)
        }

        func pageViewController(
            _ controller: UIPageViewController, viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            neighbor(of: viewController, offset: 1)
        }

        func pageViewController(
            _ controller: UIPageViewController,
            didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool
        ) {
            guard completed, let shown = controller.viewControllers?.first as? PageController else { return }
            pager.selection = shown.id
        }

        private func neighbor(of viewController: UIViewController, offset: Int) -> UIViewController? {
            guard let id = (viewController as? PageController)?.id, let index = pager.ids.firstIndex(of: id),
                  pager.ids.indices.contains(index + offset)
            else { return nil }
            return makePage(pager.ids[index + offset])
        }
    }
}

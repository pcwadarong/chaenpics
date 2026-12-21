import SwiftUI

/// iOS의 공유 시트. SwiftUI 시트 안에 담으면 쓸어내려 닫았을 때 끝났다는 소식이 오지 않을 수 있어 직접 띄운다.
struct ShareSheet: UIViewControllerRepresentable {
    let files: [URL]
    let finished: @MainActor (_ files: [URL], ShareOutcome) -> Void

    func makeUIViewController(context: Context) -> Presenter { Presenter(files: files, finished: finished) }
    func updateUIViewController(_ presenter: Presenter, context: Context) {}

    final class Presenter: UIViewController {
        private let files: [URL]
        private let finished: @MainActor (_ files: [URL], ShareOutcome) -> Void
        private var isPresented = false
        private var isShown = false

        init(files: [URL], finished: @escaping @MainActor (_ files: [URL], ShareOutcome) -> Void) {
            self.files = files
            self.finished = finished
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("코드로만 만든다") }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !isPresented else { return }
            isPresented = true
            let activity = UIActivityViewController(activityItems: files, applicationActivities: nil)
            // 복사는 붙여넣을 때 파일을 읽는다. 공유가 끝나고 파일을 지우면 에러 없이 아무것도 붙지 않는다.
            activity.excludedActivityTypes = [.copyToPasteboard]
            activity.completionWithItemsHandler = { [weak activity, files, finished] type, isCompleted, _, error in
                if isCompleted { return finished(files, .completed) }
                let outcome = error == nil ? ShareOutcome.cancelled : .failed
                // "파일에 저장"을 열었다 취소하면 공유 시트는 그대로 떠 있다. 다른 것을 고를 수 있으니 닫힐 때까지 기다린다.
                guard type != nil, let activity, activity.isOnScreen else { return finished(files, outcome) }
                Task {
                    while activity.isOnScreen { try? await Task.sleep(for: .milliseconds(200)) }
                    finished(files, outcome)
                }
            }
            // 다른 화면을 띄우는 중이거나 창에 붙지 않았으면 present가 조용히 실패하고 끝났다는 소식도 오지 않는다.
            // 그러면 "공유하는 중"에서 빠져나갈 버튼이 없고 파일도 지울 수 없어, 실패로 알려 다시 공유하거나 닫게 한다.
            // present 바로 뒤에는 성공해도 띄운 쪽이 비어 있어서, 띄우기가 끝났다는 소식을 기다려 본다.
            guard view.window != nil else { return finished(files, .failed) }
            present(activity, animated: true) { [weak self] in self?.isShown = true }
            Task { [weak self, weak activity, files, finished] in
                try? await Task.sleep(for: Self.presentTimeout)
                guard let self, !isShown, activity?.presentingViewController == nil else { return }
                finished(files, .failed)
            }
        }

        /// 띄우는 애니메이션보다 넉넉하게 기다린다. 늦게 떠서 공유를 마치면 `finishSharing`이 만든 뒤 상태에서도 받는다.
        static let presentTimeout = Duration.seconds(2)
    }
}

private extension UIViewController {
    var isOnScreen: Bool { presentingViewController != nil && !isBeingDismissed }
}

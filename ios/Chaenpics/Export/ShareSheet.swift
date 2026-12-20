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
            present(activity, animated: true)
        }
    }
}

private extension UIViewController {
    var isOnScreen: Bool { presentingViewController != nil && !isBeingDismissed }
}

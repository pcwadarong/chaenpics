import UIKit

/// SwiftUI 앱이 받지 못하는 UIKit 이벤트. 앱이 뜬 때, 백그라운드 업로드가 끝나 iOS가 앱을 깨운 때, 기기 토큰을 받은 때.
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// 남은 업로드를 이어 간다. `ChaenpicsApp.init`에서는 아직 `UIApplication`을 쓸 수 없어 여기서 한다.
    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UploadCenter.shared?.resume()
        Task { await DeviceRegistrar.shared?.refresh() }
        return true
    }

    /// `registerForRemoteNotifications`의 답. 토큰은 로그에 남기지 않는다.
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { await DeviceRegistrar.shared?.received(token: deviceToken) }
    }

    /// iOS가 업로드를 끝내고 앱을 깨웠다(꺼져 있었으면 다시 띄운 뒤). `completionHandler`는 세션이 결과를 다 넘긴 뒤 부른다.
    func application(
        _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == BackgroundUploads.identifier else { return completionHandler() }
        BackgroundUploads.shared.handleEvents(completionHandler)
        UploadCenter.shared?.resume()
    }
}

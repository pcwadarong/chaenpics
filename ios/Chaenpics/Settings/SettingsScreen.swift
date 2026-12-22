import SwiftUI
import UIKit

/// 설정 탭. 지금은 알림만 있다. 시안이 없어 `docs/DESIGN.md`의 토큰과 공용 컴포넌트로 만들었다.
struct SettingsScreen: View {
    let notifier: PhoneNotifier

    /// iOS의 알림 허용. 읽기 전이면 nil이다.
    @State private var access: NotificationAccess?
    @State private var enabled: [AppNotification.Kind: Bool] = [:]
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    static let phoneKinds = AppNotification.Kind.allCases.filter { !$0.isServerPush }
    static let serverKinds = AppNotification.Kind.allCases.filter(\.isServerPush)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TabHeader(tab: .settings)
                VStack(alignment: .leading, spacing: 0) {
                    sectionTitle("알림")
                    permission
                    group("폰에서 보내는 알림", kinds: Self.phoneKinds)
                        .padding(.top, 24)
                    caption("앱을 닫을 때 사진 앱에 새로 들어온 사진을 보고 보내요. 같은 알림은 일주일에 한 번만 와요")
                    group("서버에서 보내는 알림", kinds: Self.serverKinds)
                        .padding(.top, 24)
                    caption("서버 알림은 아직 준비 중이라 오지 않아요. 고른 값은 이 폰에만 저장해 두고, 서버가 보내기 시작할 때 함께 맞춰요")
                }
                .padding(.top, 16)
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.bottom, Theme.Spacing.screenMargin)
        }
        .screenBackground()
        // 설정 앱에서 허용을 바꾸고 돌아올 수 있어 앞으로 올 때마다 다시 읽는다.
        .onChange(of: scenePhase, initial: true) {
            if scenePhase == .active { Task { access = await notifier.center.access() } }
        }
        .onAppear {
            enabled = Dictionary(uniqueKeysWithValues: AppNotification.Kind.allCases.map { ($0, notifier.settings.isEnabled($0)) })
        }
    }

    @ViewBuilder
    private var permission: some View {
        switch access {
        case nil:
            ProgressView().frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget)
        case .notDetermined:
            caption("알림을 받으려면 허용이 필요해요")
            wideButton("알림 허용", prominence: .primary) { access = await notifier.center.requestAccess() }
                .padding(.top, 8)
        case .denied:
            caption("알림이 꺼져 있어요. 설정 앱에서 Chaenpics의 알림을 켜 주세요")
            wideButton("설정 열기") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
            }
            .padding(.top, 8)
        case .allowed:
            caption("알림을 허용했어요")
        }
    }

    private func group(_ title: String, kinds: [AppNotification.Kind]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle(title)
            VStack(spacing: 0) {
                ForEach(Array(kinds.enumerated()), id: \.element) { index, kind in
                    if index > 0 { Theme.Colors.line.frame(height: Theme.Shape.divider) }
                    OnOffRow(title: kind.title, isOn: binding(kind))
                }
            }
            .outlined()
        }
    }

    private func binding(_ kind: AppNotification.Kind) -> Binding<Bool> {
        Binding {
            enabled[kind] ?? NotificationSettings.enabledDefault
        } set: { isOn in
            enabled[kind] = isOn
            Task { await notifier.setEnabled(kind, isOn) }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(Theme.Fonts.label.weight(.bold))
            .foregroundStyle(Theme.Colors.ink)
            .accessibilityAddTraits(.isHeader)
            .padding(.bottom, 8)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.caption)
            .foregroundStyle(Theme.Colors.pencil)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 8)
    }

    private func wideButton(
        _ title: String, prominence: OutlineButtonStyle.Prominence = .normal, action: @escaping () async -> Void
    ) -> some View {
        Button {
            Task { await action() }
        } label: {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: prominence))
    }
}

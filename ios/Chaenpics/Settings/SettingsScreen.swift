import SwiftUI
import UIKit

/// 설정 탭. 알림, 집 위치, 비슷한 사진 기준이 있다. 시안이 없어 `docs/DESIGN.md`의 토큰과 공용 컴포넌트로 만들었다.
struct SettingsScreen: View {
    let notifier: PhoneNotifier
    let homes: HomeLocationStore

    /// iOS의 알림 허용. 읽기 전이면 nil이다.
    @State private var access: NotificationAccess?
    @State private var enabled: [AppNotification.Kind: Bool] = [:]
    @State private var home: HomeLocation?
    @State private var homeForm: HomeLocationForm?
    @AppStorage(SimilarSettings.levelKey) private var similarLevel = SimilarSettings.levelDefault
    #if DEBUG
    @State private var showsThresholdLab = false
    #endif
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
                    caption("앱을 닫을 때와 iOS가 가끔 앱을 깨울 때 사진 앱에 새로 들어온 사진을 보고 보내요. 같은 알림은 일주일에 한 번만 와요")
                    group("서버에서 보내는 알림", kinds: Self.serverKinds)
                        .padding(.top, 24)
                    caption("서버 알림은 아직 준비 중이라 오지 않아요. 고른 값은 이 폰에만 저장해 두고, 서버가 보내기 시작할 때 함께 맞춰요")
                    sectionTitle("집 위치")
                        .padding(.top, 32)
                    homeSection
                    sectionTitle("비슷한 사진")
                        .padding(.top, 32)
                    SegmentPicker(options: SimilarSettings.Level.allCases, selection: $similarLevel, title: \.title)
                    caption("느슨할수록 구도가 조금 달라도 한 묶음이 돼요. 바꾸면 다음에 앱을 열 때 다시 묶어요. 직접 묶거나 푼 묶음은 그대로예요")
                    #if DEBUG
                    sectionTitle("개발용")
                        .padding(.top, 32)
                    wideButton("기준값 실험실") { showsThresholdLab = true }
                    caption("Debug와 Local 빌드에만 있어요. 사진 앱의 사진으로 비슷한 사진과 얼굴의 기준값을 재요")
                    #endif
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
            home = homes.home
        }
        #if DEBUG
        // 기준값 실험실은 Release에 넣지 않는다(scripts/check-local-only.sh). 설정 탭에 내비게이션을 두지 않으려고 화면을 덮어 연다.
        .fullScreenCover(isPresented: $showsThresholdLab) {
            ThresholdLabScreen()
                .environment(\.returnToDepth) { _ in showsThresholdLab = false }
        }
        #endif
        .sheet(item: $homeForm) { form in
            HomeLocationSheet(form: form) { picked in
                homes.save(picked)
                home = picked
            }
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

    /// 정했으면 이름과 바꾸기·지우기, 아니면 정하기 버튼.
    @ViewBuilder
    private var homeSection: some View {
        if let home {
            VStack(spacing: 0) {
                OptionRow(title: "집") {
                    Text(home.name)
                        .font(Theme.Fonts.body)
                        .multilineTextAlignment(.trailing)
                }
                .accessibilityElement(children: .combine)
                Theme.Colors.line.frame(height: Theme.Shape.divider)
                HStack(spacing: 0) {
                    plainButton("바꾸기") { homeForm = HomeLocationForm(home: home) }
                    Theme.Colors.line.frame(width: Theme.Shape.divider)
                    plainButton("지우기") {
                        homes.clear()
                        self.home = nil
                    }
                }
            }
            .outlined()
            caption("집에서 멀리 며칠 이어 찍은 사진을 옮길 때 여행 폴더를 추천해요. 이 폰에만 저장하고 우리 서버로는 보내지 않아요")
        } else {
            wideButton("집 위치 정하기") { homeForm = HomeLocationForm(home: nil) }
            caption("정하면 집에서 멀리 며칠 이어 찍은 사진을 옮길 때 여행 폴더를 추천해요. 정하지 않으면 추천하지 않아요")
        }
    }

    private func plainButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.Colors.ink)
                .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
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

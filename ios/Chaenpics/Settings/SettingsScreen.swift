import SwiftUI
import UIKit

/// 설정 탭. 알림, 집 위치, 비슷한 사진 기준, 테마, 웹 바로가기가 있다. 시안이 없어 `docs/DESIGN.md`의 토큰과 공용 컴포넌트로 만들었다.
/// 설명 줄은 두지 않는다(소유자 결정, 2026-12-28). 놀랄 수 있는 것은 VoiceOver 힌트로만 알린다.
struct SettingsScreen: View {
    let notifier: PhoneNotifier
    let homes: HomeLocationStore

    /// iOS의 알림 허용. 읽기 전이면 nil이다.
    @State private var access: NotificationAccess?
    @State private var enabled: [AppNotification.Kind: Bool] = [:]
    @State private var home: HomeLocation?
    @State private var places: [FrequentPlace] = []
    @State private var placeEdit: PlaceEdit?
    @State private var confirmsSignOut = false
    @AppStorage(SimilarSettings.levelKey) private var similarLevel = SimilarSettings.levelDefault
    @AppStorage(AppTheme.key) private var theme = AppTheme.defaultTheme
    #if DEBUG
    @State private var showsThresholdLab = false
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    /// 로그인해야 쓰는 빌드에서만 있다(`LoginGate`).
    @Environment(\.signOut) private var signOut

    /// 이 빌드의 웹 뷰어. 목데이터와 Local 빌드에는 없다. 시험에서 바꾼다.
    var webURL = WebViewer.current

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TabHeader(tab: .settings)
                // 묶음 사이는 모두 같은 간격이다. 묶음 안은 머리글과 흰 카드이고 설명 줄은 두지 않는다.
                VStack(alignment: .leading, spacing: Self.sectionGap) {
                    permission
                    notifications
                    VStack(alignment: .leading, spacing: 0) {
                        sectionTitle("집과 자주 가는 곳")
                        placesSection
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        // 화면에는 설명 줄을 두지 않는다(소유자 결정, 2026-12-28). 바로 다시 묶지 않는다는 것은 VoiceOver로만 알린다.
                        // iOS 세그먼트는 칸마다 접근성 요소를 따로 만들어 힌트를 받지 않아, 바로 앞에 읽히는 머리글에 둔다.
                        sectionTitle("비슷한 사진")
                            .accessibilityHint("직접 묶거나 푼 건 두고, 다음에 앱을 열 때 다시 묶어요")
                        SegmentPicker(options: SimilarSettings.Level.allCases, selection: $similarLevel, title: \.title)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        sectionTitle("테마")
                        SegmentPicker(options: AppTheme.allCases, selection: $theme, title: \.title)
                    }
                    if webURL != nil || signOut != nil {
                        webAndAccount
                    }
                    #if DEBUG
                    VStack(alignment: .leading, spacing: 0) {
                        sectionTitle("개발용")
                        wideButton("기준값 실험실") { showsThresholdLab = true }
                    }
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
            places = homes.places
        }
        #if DEBUG
        // 기준값 실험실은 Release에 넣지 않는다(scripts/check-local-only.sh). 설정 탭에 내비게이션을 두지 않으려고 화면을 덮어 연다.
        .fullScreenCover(isPresented: $showsThresholdLab) {
            ThresholdLabScreen()
        }
        #endif
        // 사진을 지우지는 않지만 다른 줄과 갈리게 red로 둔다(소유자 결정, 2026-12-28). 다시 로그인하면 그대로 돌아온다.
        .dialogs { anchor in
            anchor.confirmationDialog("로그아웃할까요?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                Button("이 폰에서 로그아웃") { signOut?() }
            } message: {
                Text("올린 사진은 그대로예요. 다시 로그인하면 이어서 써요")
            }
        }
        .sheet(item: $placeEdit) { edit in
            HomeLocationSheet(form: edit.form) { picked in save(picked, for: edit) }
        }
    }

    /// 허용했으면 아무것도 두지 않는다. 켜고 끄는 줄이 그대로 상태를 보여준다.
    @ViewBuilder
    private var permission: some View {
        switch access {
        case nil:
            ProgressView().frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget)
        case .notDetermined:
            wideButton("알림 허용", prominence: .primary) { access = await notifier.center.requestAccess() }
        case .denied:
            VStack(alignment: .leading, spacing: 8) {
                Text("알림이 꺼져 있어요")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Colors.pencil)
                wideButton("설정 열기") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            }
        case .allowed:
            EmptyView()
        }
    }

    /// 집과 자주 가는 곳을 한 상자에 둔다. 정한 줄을 누르면 바꾸기와 지우기가 나온다.
    private var placesSection: some View {
        VStack(spacing: 0) {
            if let home {
                placeRow("집", detail: home.name) {
                    placeEdit = PlaceEdit(target: .home, form: HomeLocationForm(home: home))
                } remove: {
                    homes.clear()
                    self.home = nil
                }
            } else {
                Button { placeEdit = PlaceEdit(target: .home, form: HomeLocationForm(home: nil)) } label: {
                    OptionRow(title: "집") { Text("정하기").font(Theme.Fonts.body).foregroundStyle(Theme.Colors.pencil) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("집 위치 정하기")
                .accessibilityHint("집을 정하면 집과 자주 가는 곳에서 먼 사진에 여행 폴더를 추천해요")
            }
            ForEach(places) { place in
                divider
                placeRow(place.title, detail: place.label.isEmpty ? nil : place.location.name) {
                    placeEdit = PlaceEdit(
                        target: .place(place.id), form: HomeLocationForm(home: place.location, label: place.label)
                    )
                } remove: {
                    places = homes.remove(place.id)
                }
            }
            divider
            Button { placeEdit = PlaceEdit(target: .place(nil), form: HomeLocationForm(home: nil, label: "")) } label: {
                Text("+ 자주 가는 곳")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.ink)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("자주 가는 곳 더하기")
        }
        .card()
    }

    /// 이름과 장소. 누르면 바꾸기와 지우기 메뉴가 열린다.
    private func placeRow(
        _ title: String, detail: String?, change: @escaping () -> Void, remove: @escaping () -> Void
    ) -> some View {
        Menu {
            Button("바꾸기", action: change)
            Button("지우기", role: .destructive, action: remove)
        } label: {
            OptionRow(title: title) {
                if let detail {
                    Text(detail)
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.Colors.pencil)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func save(_ picked: HomeLocation, for edit: PlaceEdit) {
        switch edit.target {
        case .home:
            homes.save(picked)
            home = picked
        case .place(let id):
            places = homes.save(FrequentPlace(id: id ?? UUID(), label: edit.form.trimmedLabel, location: picked))
        }
    }

    private var divider: some View { Theme.Colors.divider.frame(height: Theme.Shape.divider) }

    /// 폰이 보내는 것과 서버가 보내는 것을 나누지 않고 한 카드에 둔다. 어느 쪽이든 끄는 곳은 여기 하나다.
    /// 모든 종류가 일주일에 한 번까지만 온다(폰은 `NotificationLimiter`, 서버는 `api/src/jobs/notify.ts`의 `RESEND_AFTER_MS`).
    private var notifications: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle("알림")
            VStack(spacing: 0) {
                ForEach(Array(AppNotification.Kind.allCases.enumerated()), id: \.element) { index, kind in
                    if index > 0 { divider }
                    OnOffRow(title: kind.title, isOn: binding(kind), note: "주 1회")
                }
            }
            .card()
        }
    }

    /// 머리글 없이 한 카드에 둔다. 줄 하나로 무엇인지 읽힌다.
    private var webAndAccount: some View {
        VStack(spacing: 0) {
            if let webURL {
                Link(destination: webURL) {
                    OptionRow(title: "웹으로 보기") {
                        Image(systemName: "arrow.up.right")
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.Colors.pencil)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.plain)
            }
            if signOut != nil {
                if webURL != nil { divider }
                Button { confirmsSignOut = true } label: {
                    Text("로그아웃")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.Colors.red)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .card()
    }

    private func binding(_ kind: AppNotification.Kind) -> Binding<Bool> {
        Binding {
            enabled[kind] ?? NotificationSettings.enabledDefault
        } set: { isOn in
            enabled[kind] = isOn
            Task {
                await notifier.setEnabled(kind, isOn)
                // 서버 알림의 값은 등록한 기기와 함께 서버에 있다. 로그아웃돼 있거나 토큰이 아직 없으면 보내지 않는다.
                if kind.isServerPush { await DeviceRegistrar.shared?.sync() }
            }
        }
    }

    private static let sectionGap: CGFloat = 32

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(Theme.Fonts.label.weight(.bold))
            .foregroundStyle(Theme.Colors.ink)
            .accessibilityAddTraits(.isHeader)
            .padding(.bottom, 8)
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

/// 시트로 고르는 곳. 집이거나, 자주 가는 곳(새로 더하면 id가 nil)이다.
private struct PlaceEdit: Identifiable {
    enum Target {
        case home
        case place(FrequentPlace.ID?)
    }

    let target: Target
    let form: HomeLocationForm

    var id: ObjectIdentifier { ObjectIdentifier(form) }
}

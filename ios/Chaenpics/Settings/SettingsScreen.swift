import SwiftUI
import UIKit

/// 설정 탭. 알림, 집 위치, 비슷한 사진 기준, 웹 바로가기가 있다. 시안이 없어 `docs/DESIGN.md`의 토큰과 공용 컴포넌트로 만들었다.
/// 설명 글은 없으면 잘못 고르거나 놀랄 것만 한 줄로 둔다.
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
    #if DEBUG
    @State private var showsThresholdLab = false
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    /// 로그인해야 쓰는 빌드에서만 있다(`LoginGate`).
    @Environment(\.signOut) private var signOut

    static let phoneKinds = AppNotification.Kind.allCases.filter { !$0.isServerPush }
    static let serverKinds = AppNotification.Kind.allCases.filter(\.isServerPush)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TabHeader(tab: .settings)
                VStack(alignment: .leading, spacing: 0) {
                    permission
                    group("폰에서 보내는 알림", kinds: Self.phoneKinds)
                    caption("같은 알림은 일주일에 한 번만 와요")
                    group("서버에서 보내는 알림", kinds: Self.serverKinds)
                        .padding(.top, 24)
                    caption("아직 준비 중이라 오지 않아요")
                    sectionTitle("집과 자주 가는 곳")
                        .padding(.top, 32)
                    placesSection
                    sectionTitle("비슷한 사진")
                        .padding(.top, 32)
                    SegmentPicker(options: SimilarSettings.Level.allCases, selection: $similarLevel, title: \.title)
                    caption("직접 묶거나 푼 건 두고, 다음에 앱을 열 때 다시 묶어요")
                    if let webURL = WebViewer.current {
                        sectionTitle("웹")
                            .padding(.top, 32)
                        WebLinkSection(url: webURL)
                        caption("컴퓨터에서 열려면 주소를 복사하거나 공유해요")
                    }
                    if signOut != nil {
                        sectionTitle("계정")
                            .padding(.top, 32)
                        wideButton("로그아웃") { confirmsSignOut = true }
                    }
                    #if DEBUG
                    sectionTitle("개발용")
                        .padding(.top, 32)
                    wideButton("기준값 실험실") { showsThresholdLab = true }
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
        // 지우는 것이 아니라 red를 쓰지 않는다. 다시 로그인하면 그대로 돌아온다.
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
                .padding(.bottom, 24)
        case .notDetermined:
            wideButton("알림 허용", prominence: .primary) { access = await notifier.center.requestAccess() }
                .padding(.bottom, 24)
        case .denied:
            VStack(alignment: .leading, spacing: 8) {
                Text("알림이 꺼져 있어요")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Colors.pencil)
                wideButton("설정 열기") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            }
            .padding(.bottom, 24)
        case .allowed:
            EmptyView()
        }
    }

    /// 집과 자주 가는 곳을 한 상자에 둔다. 정한 줄을 누르면 바꾸기와 지우기가 나온다.
    /// 자주 가는 곳은 집을 정해야 쓰여서, 집이 없으면 그것부터 알린다.
    private var placesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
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
            caption(home == nil ? "집을 정하면 집과 자주 가는 곳에서 먼 사진에 여행 폴더를 추천해요" : "이 폰에만 저장해요")
        }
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

    private func group(_ title: String, kinds: [AppNotification.Kind]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle(title)
            VStack(spacing: 0) {
                ForEach(Array(kinds.enumerated()), id: \.element) { index, kind in
                    if index > 0 { Theme.Colors.divider.frame(height: Theme.Shape.divider) }
                    OnOffRow(title: kind.title, isOn: binding(kind))
                }
            }
            .card()
        }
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

import Observation
import SwiftUI

/// 집이나 자주 가는 곳을 고르는 순서. 검색해서 지도를 옮기거나 지도를 직접 움직이고, 가운데를 그 위치로 정한다(`PlaceSearch`).
@MainActor @Observable
final class HomeLocationForm: Identifiable {
    /// 자주 가는 곳에 붙이는 이름("회사"). 집을 고를 때는 nil이라 이름 칸이 없다.
    var label: String?
    let search: PlaceSearch
    private(set) var isSaving = false

    private let lookup: any PlaceLookup

    /// `home`은 고치는 곳의 지금 위치다. 새로 정하면 nil이다.
    init(
        home: HomeLocation?, label: String? = nil, lookup: any PlaceLookup = AppleGeocoder(),
        search: @escaping (String, Coordinate) async throws -> [PlaceSearch.Place] = PlaceSearch.appleSearch
    ) {
        self.label = label
        self.lookup = lookup
        self.search = PlaceSearch(start: home?.coordinate, search: search)
    }

    var isHome: Bool { label == nil }

    /// 앞뒤 빈칸을 뺀 이름. 비었으면 설정 탭이 장소 이름을 보인다.
    var trimmedLabel: String { (label ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 지도 가운데를 집으로 만든다. 이름은 사진의 긴 장소 이름처럼 주소로 짓고, 주소를 받지 못하면 검색한 이름이나 "고른 위치"다.
    /// 이름을 못 지어도 위치는 정한다. 추천에 쓰는 건 좌표라서다.
    func makeHome() async -> HomeLocation {
        isSaving = true
        defer { isSaving = false }
        let coordinate = search.center
        let address = try? await lookup.address(at: coordinate)
        let name = address.flatMap(PlaceNames.init)?.detail ?? search.picked?.title ?? "고른 위치"
        return HomeLocation(coordinate: coordinate, name: name)
    }
}

/// 집이나 자주 가는 곳을 고르는 시트. (자주 가는 곳이면 이름 칸,) 검색 칸, 지도, 정하기 버튼 순서다.
struct HomeLocationSheet: View {
    @State var form: HomeLocationForm
    let save: (HomeLocation) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: form.isHome ? "집 위치" : "자주 가는 곳", isCloseDisabled: form.isSaving) {
            if let label = Binding($form.label) {
                OutlineTextField(label: "이름 (예: 회사)", text: label)
            }
            Text("이 폰에만 저장하고, 검색과 주소 찾기는 Apple 지도로 해요")
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
                .fixedSize(horizontal: false, vertical: true)
            PlaceSearchMap(search: form.search, mapLabel: form.isHome ? "집 위치를 고르는 지도" : "자주 가는 곳을 고르는 지도")
                .disabled(form.isSaving)
            Text("지도를 움직여 가운데 네모를 \(form.isHome ? "집" : "그곳")에 맞춰요")
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
            Button {
                Task {
                    save(await form.makeHome())
                    dismiss()
                }
            } label: {
                Text(form.isSaving ? "정하는 중" : "이 위치로 정하기").frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .primary))
            .disabled(form.isSaving)
        }
    }
}

import MapKit
import Observation
import SwiftUI

/// 집이나 자주 가는 곳을 고르는 순서. 검색해서 지도를 옮기거나 지도를 직접 움직이고, 가운데를 그 위치로 정한다.
@MainActor @Observable
final class HomeLocationForm: Identifiable {
    struct Place: Identifiable, Hashable {
        let id = UUID()
        let title: String
        let subtitle: String?
        let coordinate: Coordinate
        /// 결과의 길 이름과 번지. 친 주소와 같은 곳인지 볼 때만 쓴다.
        var street: String?
        var number: String?
    }

    var query = "" {
        didSet { searchMessage = nil }
    }
    /// 자주 가는 곳에 붙이는 이름("회사"). 집을 고를 때는 nil이라 이름 칸이 없다.
    var label: String?
    /// 지도 가운데. 지도를 다 움직였을 때만 바뀐다.
    var center: Coordinate
    private(set) var results: [Place] = []
    private(set) var isSearching = false
    private(set) var isSaving = false
    private(set) var searchMessage: String?
    /// 검색 결과를 눌러 옮긴 자리. 지도를 다시 움직이면 지운다.
    private(set) var picked: Place?

    private let lookup: any PlaceLookup
    /// 찾을 말과 지금 지도 가운데. 가운데 가까운 곳이 먼저 나온다.
    private let search: (String, Coordinate) async throws -> [Place]

    /// 처음 열 때 지도가 보여 줄 곳. 집이 없으면 한국 전체다.
    let initialRegion: MKCoordinateRegion

    /// `home`은 고치는 곳의 지금 위치다. 새로 정하면 nil이다.
    init(
        home: HomeLocation?, label: String? = nil, lookup: any PlaceLookup = AppleGeocoder(),
        search: @escaping (String, Coordinate) async throws -> [Place] = HomeLocationForm.appleSearch
    ) {
        self.label = label
        self.lookup = lookup
        self.search = search
        let start = home?.coordinate ?? Coordinate(lat: 36.4, lng: 127.9)
        center = start
        initialRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: start.lat, longitude: start.lng),
            span: home == nil ? MKCoordinateSpan(latitudeDelta: 5, longitudeDelta: 5)
                : MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
        )
    }

    var isHome: Bool { label == nil }

    /// 앞뒤 빈칸을 뺀 이름. 비었으면 설정 탭이 장소 이름을 보인다.
    var trimmedLabel: String { (label ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    var canSearch: Bool { !isSearching && !isSaving && !query.trimmingCharacters(in: .whitespaces).isEmpty }

    func runSearch() async {
        guard canSearch else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            results = Array(try await search(query.trimmingCharacters(in: .whitespaces), center).prefix(5))
            searchMessage = results.isEmpty ? "찾는 곳이 없어요" : nil
        } catch is CancellationError {
        } catch {
            results = []
            searchMessage = "찾지 못했어요. 인터넷 연결을 확인해 주세요"
        }
    }

    func pick(_ place: Place) {
        picked = place
        center = place.coordinate
        results = []
    }

    /// 지도를 손으로 움직였을 때. 검색 결과로 옮긴 자리와 다르면 그 이름을 쓰지 않는다.
    func moved(to coordinate: Coordinate) {
        center = coordinate
        if let picked, picked.coordinate.distance(to: coordinate) > 50 { self.picked = nil }
    }

    /// 지도 가운데를 집으로 만든다. 이름은 사진의 긴 장소 이름처럼 주소로 짓고, 주소를 받지 못하면 검색한 이름이나 "고른 위치"다.
    /// 이름을 못 지어도 위치는 정한다. 추천에 쓰는 건 좌표라서다.
    func makeHome() async -> HomeLocation {
        isSaving = true
        defer { isSaving = false }
        let coordinate = center
        let address = try? await lookup.address(at: coordinate)
        let name = address.flatMap(PlaceNames.init)?.detail ?? picked?.title ?? "고른 위치"
        return HomeLocation(coordinate: coordinate, name: name)
    }

    /// 찾을 말이 한글 주소면 애플 지도가 알아듣게 다듬고, 결과 중 친 주소와 길 이름과 번지가 같은 곳만 준다.
    /// 맞는 곳이 없으면 시·구를 빼고 한 번 더 찾는다. 애플에 묻는 건 한 번 찾을 때 두 번까지다.
    /// 그래도 번지까지 맞는 곳이 없으면 번지 없이 그 길 자체인 결과만 보인다. 다른 번지나 다른 길을 맞는 것처럼
    /// 보여 주는 것보다 못 찾았다고 하는 편이 낫다. 처음 결과에 한글 길 이름이 하나도 없으면(외국) 그대로 보인다.
    nonisolated static func find(
        _ text: String, using search: (String) async throws -> [Place]
    ) async throws -> [Place] {
        let query = AddressQuery.normalized(text)
        guard let address = AddressQuery(query) else { return try await search(query) }
        let isSame = { (place: Place) in address.matches(street: place.street, number: place.number) }
        let isWholeStreet = { (place: Place) in address.isStreet(place.street) && place.number == nil }

        let first = try await search(query)
        let found = first.filter(isSame)
        if !found.isEmpty { return found }
        // 한글로 친 외국 주소("샹젤리제 거리 101")는 길 이름이 맞을 수 없어서 거르지 않는다.
        if !first.isEmpty, !first.contains(where: { $0.street?.contains(/[가-힣]/) ?? false }) { return first }
        let again = address.streetOnly == query ? [] : try await search(address.streetOnly)
        let foundAgain = again.filter(isSame)
        if !foundAgain.isEmpty { return address.ranked(foundAgain, address: \.subtitle) }
        let streets = first.filter(isWholeStreet)
        return streets.isEmpty ? address.ranked(again.filter(isWholeStreet), address: \.subtitle) : streets
    }

    /// 애플 지도 검색. 앱의 위치 권한은 쓰지 않는다.
    nonisolated static func appleSearch(_ query: String, near center: Coordinate) async throws -> [Place] {
        try await find(query) { try await mapSearch($0, near: center) }
    }

    /// 범위를 주지 않으면 기기 지역 근처를 먼저 찾아 엉뚱한 나라가 나와서, 지금 지도 가운데 둘레를 먼저 찾게 한다.
    /// 찾는 곳이 없을 때도 애플 지도는 오류를 던져서, 연결 문제와 가르려고 빈 결과로 바꾼다.
    nonisolated private static func mapSearch(_ query: String, near center: Coordinate) async throws -> [Place] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: center.lat, longitude: center.lng),
            span: MKCoordinateSpan(latitudeDelta: 5, longitudeDelta: 5)
        )
        let response: MKLocalSearch.Response
        do {
            response = try await MKLocalSearch(request: request).start()
        } catch let error as MKError where error.code == .placemarkNotFound {
            return []
        }
        return response.mapItems.map { item in
            let placemark = item.placemark
            return Place(
                title: item.name ?? query, subtitle: placemark.title,
                coordinate: Coordinate(lat: placemark.coordinate.latitude, lng: placemark.coordinate.longitude),
                street: placemark.thoroughfare, number: placemark.subThoroughfare
            )
        }
    }
}

/// 집이나 자주 가는 곳을 고르는 시트. (자주 가는 곳이면 이름 칸,) 검색 칸, 지도, 정하기 버튼 순서다.
struct HomeLocationSheet: View {
    @State var form: HomeLocationForm
    let save: (HomeLocation) -> Void

    @State private var position: MapCameraPosition
    @Environment(\.dismiss) private var dismiss

    init(form: HomeLocationForm, save: @escaping (HomeLocation) -> Void) {
        _form = State(initialValue: form)
        self.save = save
        _position = State(initialValue: .region(form.initialRegion))
    }

    var body: some View {
        SheetScaffold(title: form.isHome ? "집 위치" : "자주 가는 곳", isCloseDisabled: form.isSaving) {
            if let label = Binding($form.label) {
                OutlineTextField(label: "이름 (예: 회사)", text: label)
            }
            Text("이 폰에만 저장하고, 검색과 주소 찾기는 Apple 지도로 해요")
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
                .fixedSize(horizontal: false, vertical: true)
            searchField
            if !form.results.isEmpty { results }
            if let message = form.searchMessage { ErrorText(message) }
            map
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

    private var searchField: some View {
        HStack(spacing: 8) {
            OutlineTextField(label: "장소나 주소 검색", text: $form.query)
                .submitLabel(.search)
                .onSubmit { Task { await form.runSearch() } }
            Button {
                Task { await form.runSearch() }
            } label: {
                Text(form.isSearching ? "찾는 중" : "찾기")
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
            .disabled(!form.canSearch)
        }
    }

    private var results: some View {
        VStack(spacing: 0) {
            ForEach(form.results) { place in
                if place.id != form.results.first?.id { Theme.Colors.divider.frame(height: Theme.Shape.divider) }
                Button {
                    form.pick(place)
                    withAnimation {
                        position = .region(MKCoordinateRegion(
                            center: CLLocationCoordinate2D(latitude: place.coordinate.lat, longitude: place.coordinate.lng),
                            span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
                        ))
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(place.title).font(Theme.Fonts.body)
                        if let subtitle = place.subtitle {
                            Text(subtitle).font(Theme.Fonts.caption).foregroundStyle(Theme.Colors.pencil)
                        }
                    }
                    .foregroundStyle(Theme.Colors.ink)
                    .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .card()
    }

    private var map: some View {
        Map(position: $position, interactionModes: [.pan, .zoom])
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            .mapControlVisibility(.hidden)
            .onMapCameraChange(frequency: .onEnd) { context in
                form.moved(to: Coordinate(lat: context.region.center.latitude, lng: context.region.center.longitude))
            }
            // 가운데 표시. 사진 핀처럼 모서리 없는 네모다.
            .overlay {
                Rectangle()
                    .fill(Theme.Colors.accent)
                    .frame(width: 14, height: 14)
                    .border(Theme.Colors.ink, width: Theme.Shape.outline)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(height: 320)
            .accessibilityLabel(form.isHome ? "집 위치를 고르는 지도" : "자주 가는 곳을 고르는 지도")
    }
}

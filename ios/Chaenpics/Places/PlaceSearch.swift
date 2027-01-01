import MapKit
import Observation
import SwiftUI

/// 장소를 검색해 지도를 옮기거나 지도를 직접 움직여 한 자리를 고르는 순서. 지도 가운데가 고른 자리다.
/// 설정의 집과 자주 가는 곳(`HomeLocationForm`), 고른 사진에 장소 넣기(`BatchPlaceForm`)가 함께 쓴다.
@MainActor @Observable
final class PlaceSearch {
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
    /// 지도 가운데. 지도를 다 움직였을 때만 바뀐다.
    private(set) var center: Coordinate
    private(set) var results: [Place] = []
    private(set) var isSearching = false
    private(set) var searchMessage: String?
    /// 검색 결과를 눌러 옮긴 자리. 지도를 다시 움직이면 지운다.
    private(set) var picked: Place?
    /// 지도를 옮겨 보여 줄 자리. 바뀔 때마다 지도가 그 자리로 간다(`PlaceSearchMap`). 같은 자리를 다시 골라도 옮기게 id를 둔다.
    private(set) var shown: Shown?

    struct Shown: Equatable {
        let id = UUID()
        let coordinate: Coordinate
    }

    /// 찾을 말과 지금 지도 가운데. 가운데 가까운 곳이 먼저 나온다.
    private let search: (String, Coordinate) async throws -> [Place]

    /// 처음 열 때 지도가 보여 줄 곳. 정한 곳이 없으면 한국 전체다.
    let initialRegion: MKCoordinateRegion

    init(start: Coordinate?, search: @escaping (String, Coordinate) async throws -> [Place] = PlaceSearch.appleSearch) {
        self.search = search
        let coordinate = start ?? Coordinate(lat: 36.4, lng: 127.9)
        center = coordinate
        initialRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: coordinate.lat, longitude: coordinate.lng),
            span: start == nil ? MKCoordinateSpan(latitudeDelta: 5, longitudeDelta: 5)
                : MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
        )
    }

    var canSearch: Bool { !isSearching && !query.trimmingCharacters(in: .whitespaces).isEmpty }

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
        show(place.coordinate)
        picked = place
    }

    /// 지도를 그 자리로 옮긴다. 검색 결과가 아닌 자리라 그 이름은 지운다.
    func show(_ coordinate: Coordinate) {
        picked = nil
        center = coordinate
        results = []
        shown = Shown(coordinate: coordinate)
    }

    /// 지도를 손으로 움직였을 때. 검색 결과로 옮긴 자리와 다르면 그 이름을 쓰지 않는다.
    func moved(to coordinate: Coordinate) {
        center = coordinate
        if let picked, picked.coordinate.distance(to: coordinate) > Self.sameSpot { self.picked = nil }
    }

    /// 이만큼 안쪽이면 지도를 조금 움직여도 같은 자리로 본다(m).
    static let sameSpot: Double = 50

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

/// 검색 칸, 검색 결과, 가운데 네모가 있는 지도. 고른 자리는 `PlaceSearch.center`다.
struct PlaceSearchMap: View {
    let search: PlaceSearch
    /// 지도의 보이스오버 이름. "집 위치를 고르는 지도"
    let mapLabel: String
    var mapHeight: CGFloat = 320

    @State private var position: MapCameraPosition

    init(search: PlaceSearch, mapLabel: String, mapHeight: CGFloat = 320) {
        self.search = search
        self.mapLabel = mapLabel
        self.mapHeight = mapHeight
        _position = State(initialValue: .region(search.initialRegion))
    }

    var body: some View {
        searchField
        if !search.results.isEmpty { results }
        if let message = search.searchMessage { ErrorText(message) }
        map
    }

    private var searchField: some View {
        @Bindable var search = search
        return HStack(spacing: 8) {
            OutlineTextField(label: "장소나 주소 검색", text: $search.query)
                .submitLabel(.search)
                .onSubmit { Task { await search.runSearch() } }
            Button {
                Task { await search.runSearch() }
            } label: {
                Text(search.isSearching ? "찾는 중" : "찾기")
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
            .disabled(!search.canSearch)
        }
    }

    private var results: some View {
        VStack(spacing: 0) {
            ForEach(search.results) { place in
                if place.id != search.results.first?.id { Theme.Colors.divider.frame(height: Theme.Shape.divider) }
                Button {
                    search.pick(place)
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
            .onChange(of: search.shown) { _, shown in
                guard let shown else { return }
                withAnimation {
                    position = .region(MKCoordinateRegion(
                        center: CLLocationCoordinate2D(latitude: shown.coordinate.lat, longitude: shown.coordinate.lng),
                        span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
                    ))
                }
            }
            .onMapCameraChange(frequency: .onEnd) { context in
                search.moved(to: Coordinate(lat: context.region.center.latitude, lng: context.region.center.longitude))
            }
            // 가운데 표시. 사진 핀처럼 모서리 없는 네모다. 지도는 테마를 따라 어두워져 테두리는 바뀌는 ink로 둔다.
            .overlay {
                Rectangle()
                    .fill(Theme.Colors.Fixed.accent)
                    .frame(width: 14, height: 14)
                    .border(Theme.Colors.ink, width: Theme.Shape.outline)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(height: mapHeight)
            .accessibilityLabel(mapLabel)
    }
}

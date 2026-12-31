import Foundation
import Observation

/// 고른 사진 중 위치 없는 사진에 넣을 장소를 고르는 시트. 고른 사진 모두에 맞는 같은 날 사진의 장소를 먼저 권하고,
/// 그 아래에서 검색하거나 지도를 움직여 직접 고른다. 저장은 아래 막대에서 장 수를 확인한 뒤에만 한다.
/// 집과 자주 가는 곳은 이 폰에만 둔 값이라 후보로 올리지 않는다.
@MainActor @Observable
final class BatchPlaceForm: Identifiable {
    let picker: BatchPicker
    let search: PlaceSearch
    /// 고른 사진 모두에 맞는 같은 날 사진의 장소(`PlaceBorrowing.suggestions(forAll:among:)`). 다 읽기 전이나 맞는 곳이 없으면 비어 있다.
    private(set) var suggestions: [BorrowedPlace] = []
    /// 지도 가운데의 이름을 묻는 중.
    private(set) var isNaming = false
    private(set) var namingMessage: String?

    private let lookup: any PlaceLookup
    /// 지금 기다리는 이름 묻기. 다른 장소를 고르면 바뀌어, 늦게 온 답이 나중에 고른 장소를 덮지 않는다.
    private var naming = 0

    /// `photos`는 비어 있지 않다.
    init(
        photos: [Photo], editor: PhotoEditor, lookup: any PlaceLookup = AppleGeocoder(),
        search: @escaping (String, Coordinate) async throws -> [PlaceSearch.Place] = PlaceSearch.appleSearch
    ) {
        picker = BatchPicker(photos: photos, editor: editor)
        // 고른 사진 중 위치가 있는 사진이 있으면 그 둘레에서 연다. 없으면 한국 전체다.
        self.search = PlaceSearch(start: photos.lazy.compactMap(\.location).first, search: search)
        self.lookup = lookup
    }

    /// 막대가 확인하려는 장소.
    var picked: BorrowedPlace? {
        guard case .place(let place) = picker.batch?.target.action else { return nil }
        return place
    }

    /// 받아 둔 목록에서 찾는다. 추천만을 위해 서버에 새로 묻지 않는다. 고른 장 수만큼 전체를 훑어서 메인 스레드 밖에서 센다.
    func loadSuggestions(from repository: any PhotoRepository) async {
        guard let photos = try? await repository.allPhotos() else { return }
        let targets = picker.photos
        suggestions = await Task.detached { PlaceBorrowing.suggestions(forAll: targets, among: photos) }.value
    }

    /// 권한 장소를 막대에 올리고 지도를 그 자리로 옮긴다. 저장은 막대의 확인 버튼이 한다.
    /// 지도의 이름을 묻는 중이었으면 그 답은 버린다.
    func pick(_ place: BorrowedPlace) {
        guard picker.canPick else { return }
        naming += 1
        isNaming = false
        namingMessage = nil
        picker.pick(.place(place))
        search.show(place.location)
    }

    /// 지도 가운데를 막대에 올린다. 이름은 이름 채우기와 같은 규칙(`PlaceNames`)으로 짓는다.
    /// 주소가 없는 자리면 좌표만 넣고, 묻지 못했으면 올리지 않는다. 이름 없이 넣으면 채우기가 나중에 이름을 채워
    /// 되돌리기가 `changed_later`로 막힌다(`BorrowedPlace.init(source:)`).
    func pickMapCenter() async {
        guard picker.canPick, !isNaming else { return }
        naming += 1
        let request = naming
        isNaming = true
        namingMessage = nil
        defer { if request == naming { isNaming = false } }
        let coordinate = search.center
        let names: PlaceNames?
        do {
            names = try await lookup.address(at: coordinate).flatMap(PlaceNames.init)
        } catch is CancellationError {
            return
        } catch {
            if request == naming { namingMessage = "장소 이름을 찾지 못했어요. 인터넷 연결을 확인해 주세요" }
            return
        }
        // 묻는 사이에 다른 장소를 골랐거나 지도를 옮겼으면 올리지 않는다. 검색 결과로 옮긴 지도가 멈추며 조금 밀린 것은 같은 자리다.
        guard request == naming, search.center.distance(to: coordinate) <= PlaceSearch.sameSpot, picker.canPick else { return }
        picker.pick(.place(BorrowedPlace(picked: coordinate, names: names)))
    }

    /// 지도를 움직이면 지도에서 고른 자리를 내린다. 막대가 지금 지도 가운데가 아닌 자리를 확인하게 두지 않는다.
    func mapMoved() {
        guard let picked, picked.sourceId == nil,
              picked.location.distance(to: search.center) > PlaceSearch.sameSpot else { return }
        picker.pick(nil)
    }
}

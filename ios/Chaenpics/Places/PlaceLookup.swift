import CoreLocation

/// 좌표를 주소로 바꾼다. 테스트는 네트워크 없이 정해 둔 주소를 주는 것으로 바꾼다.
protocol PlaceLookup: Sendable {
    /// 그 자리에 주소가 없으면(바다 한가운데) nil이다. 네트워크 문제로 물을 수 없었으면 `PlaceLookupUnavailable`을,
    /// 그 밖의 이유로 답을 받지 못했으면 `PlaceLookupFailed`를 던진다.
    func address(at coordinate: Coordinate) async throws -> PlaceAddress?
}

/// 지금은 물을 수 없다. 네트워크가 없거나, 짧은 시간에 너무 많이 물어 애플이 거절한 것이다.
/// 애플은 두 경우를 같은 에러(`CLError.network`)로 주어서, 받는 쪽이 네트워크 상태를 보고 가른다.
struct PlaceLookupUnavailable: Error, Equatable {}

/// 네트워크가 아닌 이유로 이 자리를 묻지 못했다. 기다려도 나아진다는 보장이 없어 이번에는 이 사진을 건너뛴다.
struct PlaceLookupFailed: Error, Equatable {}

/// iOS 17에서 쓸 수 있는 역지오코딩은 CoreLocation의 `CLGeocoder`뿐이다. MapKit의 `MKReverseGeocodingRequest`는 iOS 26부터다.
/// 앱의 위치 권한은 필요 없다. 사진에 이미 있는 좌표를 묻는 것이라서다.
struct AppleGeocoder: PlaceLookup {
    /// 기기 언어와 상관없이 한국어 이름("애월읍", "파리")으로 받는다. 검색과 날짜 머리글이 한국어 이름을 쓴다.
    private static let locale = Locale(identifier: "ko_KR")

    func address(at coordinate: Coordinate) async throws -> PlaceAddress? {
        let location = CLLocation(latitude: coordinate.lat, longitude: coordinate.lng)
        do {
            // 한 `CLGeocoder`는 한 번에 하나만 묻는다. 부를 때마다 새로 만들어 앞의 요청이 끝나지 않았어도 엇갈리지 않게 한다.
            let placemarks = try await CLGeocoder().reverseGeocodeLocation(location, preferredLocale: Self.locale)
            return placemarks.first.map { placemark in
                PlaceAddress(
                    countryCode: placemark.isoCountryCode, administrativeArea: placemark.administrativeArea,
                    locality: placemark.locality, subLocality: placemark.subLocality
                )
            }
        } catch let error as CLError where error.code == .geocodeFoundNoResult {
            return nil
        } catch let error as CLError where error.code == .network {
            throw PlaceLookupUnavailable()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PlaceLookupFailed()
        }
    }
}

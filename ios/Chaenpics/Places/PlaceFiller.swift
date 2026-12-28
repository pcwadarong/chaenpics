import CryptoKit
import Foundation
import Security

/// 위치가 있는데 장소 이름이 비어 있는 사진에 좌표로 이름을 찾아 채운다(`docs/PLAN.md` "장소 이름과 지도").
///
/// - 빈 칸만 채운다. 이름이 이미 있으면 사람이 고쳤든 앞에서 찾았든 건드리지 않는다.
/// - 애플의 역지오코딩은 앱마다 짧은 시간에 물을 수 있는 수가 정해져 있어서 `Pacing.requestGap`마다 하나씩 묻는다.
///   거절당하면 쉬었다가 같은 사진부터 다시 묻고, 거절이 이어지면 쉬는 시간을 두 배씩 늘린다.
/// - 네트워크가 없으면 묻지도 쓰지도 않고 멈춘다. 네트워크가 돌아오거나 앱을 다시 열면 다시 부른다.
/// - 이어서 하기는 따로 적어 두지 않는다. 저장된 이름이 진실이라, 다시 부르면 아직 빈 사진부터 묻는다.
///   주소가 없다고 답한 자리(바다 한가운데)만 `PlaceLookupMisses`에 남겨 다시 묻지 않는다.
/// - 쓰기는 사람이 고칠 때와 같은 `editPhotos`로 한 장씩 보낸다. 서버에 변경 기록이 남아 되돌릴 수 있다.
///   여러 장을 한 요청에 담으면 사용자가 확인한 장 수가 있어야 해서(AGENTS.md 0-6) 한 장씩 보낸다.
///   찾은 이름을 모았다가 몰아서 보낸다. 묶음마다 받아 둔 목록에서 지금 값을 한 번 읽고 보낸다.
///   쓰기의 답이 받아 둔 목록에 들어가서 쓰기마다 목록 전체를 다시 받지 않는다(docs/CACHING.md 9).
///
/// 좌표와 찾은 이름은 개인 정보라 로그에 남기지 않는다.
actor PlaceFiller {
    enum Outcome: Equatable, Sendable {
        /// 채울 수 있는 사진을 모두 채웠다.
        case finished
        /// 네트워크가 없어 멈췄다.
        case offline
        /// 저장소를 읽지 못했다. 다음에 부르면 다시 한다.
        case failed
        /// 앞에서 부른 것이 아직 돌고 있다.
        case busy
    }

    struct Pacing: Sendable {
        /// 묻기 사이의 간격. 애플은 한도를 밝히지 않고, 분당 50번 안쪽이 안전하다고 알려져 있어 그 아래로 둔다.
        var requestGap: Duration = .seconds(2)
        /// 거절당했을 때 처음 쉬는 시간. 거절이 이어지면 두 배씩 늘려 `longestPause`까지 쉰다.
        var firstPause: Duration = .seconds(60)
        var longestPause: Duration = .seconds(600)
        /// 이만큼 찾으면 저장한다.
        var batchSize = 20
        /// 한 사진을 연달아 거절당하면 이번에는 그 사진을 건너뛴다. 그 자리만 계속 거절되면 뒤의 사진이 영영 이름을 얻지 못한다.
        var maxRefusalsPerPhoto = 5
        /// 네트워크가 아닌 이유로 연달아 이만큼 묻지 못하면 이번 실행을 끝낸다. 애플이 거절을 다른 코드로 줄 때
        /// 남은 사진 전부를 2초 간격으로 묻지 않게 한다.
        var maxFailuresInRow = 5
    }

    private let repository: any PhotoRepository
    private let lookup: any PlaceLookup
    private let misses: PlaceLookupMisses
    private let isOnline: @Sendable () -> Bool
    private let sleep: @Sendable (Duration) async throws -> Void
    private let pacing: Pacing
    private let resendUnsent: @Sendable () async throws -> Void
    private var isRunning = false

    /// `resendUnsent`는 앞에서 답을 못 받고 남은 채우기 쓰기를 정리한다. 서버 저장소만 그런 것이 남는다.
    init(
        repository: any PhotoRepository, lookup: any PlaceLookup, misses: PlaceLookupMisses,
        isOnline: @escaping @Sendable () -> Bool, pacing: Pacing = Pacing(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        resendUnsent: @escaping @Sendable () async throws -> Void = {}
    ) {
        self.resendUnsent = resendUnsent
        self.repository = repository
        self.lookup = lookup
        self.misses = misses
        self.isOnline = isOnline
        self.pacing = pacing
        self.sleep = sleep
    }

    /// 이름을 찾을 사진. 최근에 찍은 사진부터 채워서 막 올린 사진이 먼저 이름을 얻는다.
    static func targets(in photos: [Photo], misses: PlaceLookupMisses) -> [Photo] {
        photos
            .filter { photo in
                guard let location = photo.location, photo.placeName == nil || photo.placeDetail == nil else { return false }
                return !misses.contains(photo.id, at: location)
            }
            .sorted { ($0.takenAt, $0.id) > ($1.takenAt, $1.id) }
    }

    func run() async -> Outcome {
        guard !isRunning else { return .busy }
        isRunning = true
        defer { isRunning = false }
        guard isOnline() else { return .offline }
        // 조회와 상관없이 먼저 한다. 다음 조회가 "주소 없음"이면 그 사진은 다시 대상이 되지 않는다.
        guard (try? await resendUnsent()) != nil else { return isOnline() ? .failed : .offline }
        guard let photos = try? await repository.allPhotos() else { return .failed }
        misses.keep(only: Set(photos.map(\.id)))

        let targets = Self.targets(in: photos, misses: misses)
        // 같은 자리에서 여러 장을 찍으면 한 번만 묻는다.
        var answers: [PlaceLookupMisses.Spot: PlaceNames?] = [:]
        var found: [Photo.ID: Found] = [:]
        var pause = pacing.firstPause
        var refusals = 0
        var failures = 0
        var index = 0
        // 네트워크가 없거나 멈추라고 했으면 찾은 것을 쓰지 않고 버린다. 다음에 다시 찾는다.
        // 쓰다가 답을 못 받으면 그 변경이 기기에 남아, 사용자가 그 사진을 고칠 때 먼저 확인하라고 막기 때문이다.
        while index < targets.count {
            guard !Task.isCancelled else { return .finished }
            guard isOnline() else { return .offline }
            let photo = targets[index]
            guard let location = photo.location else { index += 1; continue }
            let spot = PlaceLookupMisses.Spot(location)
            let names: PlaceNames?
            if let answer = answers[spot] {
                names = answer
            } else {
                do {
                    names = try await lookup.address(at: location).flatMap(PlaceNames.init)
                    try await sleep(pacing.requestGap)
                } catch is PlaceLookupUnavailable {
                    guard isOnline() else { return .offline }
                    // 네트워크가 있는데 못 물었으면 한도에 걸린 것으로 본다. 찾은 것은 먼저 저장하고 쉰 뒤 같은 사진부터 묻는다.
                    guard await save(found) else { return .offline }
                    found = [:]
                    do { try await sleep(pause) } catch { return .finished }
                    pause = min(pause * 2, pacing.longestPause)
                    refusals += 1
                    if refusals >= pacing.maxRefusalsPerPhoto { refusals = 0; index += 1 }
                    continue
                } catch is PlaceLookupFailed {
                    // 이번에는 건너뛰고 다음에 부를 때 다시 묻는다. 주소가 없는 것과 달라 기억하지 않는다.
                    refusals = 0
                    failures += 1
                    if failures >= pacing.maxFailuresInRow { return await save(found) ? .finished : .offline }
                    index += 1
                    guard (try? await sleep(pacing.requestGap)) != nil else { return .finished }
                    continue
                } catch {
                    return .finished
                }
                pause = pacing.firstPause
                refusals = 0
                failures = 0
                answers[spot] = names
            }
            if let names {
                found[photo.id] = Found(location: location, names: names)
            } else {
                misses.insert(photo.id, at: location)
            }
            index += 1
            if found.count >= pacing.batchSize {
                guard await save(found) else { return .offline }
                found = [:]
            }
        }
        return await save(found) ? .finished : .offline
    }

    private struct Found {
        let location: Coordinate
        let names: PlaceNames
    }

    /// 찾은 이름을 빈 칸에만 쓴다. 쓰기 직전에 받아 둔 목록을 다시 읽어, 그사이에 이름이 생겼거나 위치가 바뀐 사진은 건너뛴다.
    /// 서버에 묻지 않는다. 장소 이름을 쓰는 곳이 이 앱뿐이고, 이 앱의 쓰기는 답으로 받아 둔 목록에 들어간다(docs/CACHING.md 9).
    /// 네트워크 문제로 쓰지 못했으면 false다. 남은 것은 다음에 부를 때 다시 찾는다.
    private func save(_ found: [Photo.ID: Found]) async -> Bool {
        guard !found.isEmpty else { return true }
        guard isOnline(), !Task.isCancelled, let photos = try? await repository.allPhotos() else { return false }
        let current = Dictionary(photos.map { ($0.id, $0) }) { first, _ in first }
        for (photoId, entry) in found.sorted(by: { $0.key < $1.key }) {
            guard let photo = current[photoId], photo.location == entry.location else { continue }
            var edits = PhotoEdits()
            if photo.placeDetail == nil { edits.placeDetail = .set(entry.names.detail) }
            if photo.placeName == nil { edits.placeName = .set(entry.names.short) }
            guard edits != PhotoEdits() else { continue }
            guard isOnline(), !Task.isCancelled else { return false }
            do {
                // 채우기라는 표시를 대기 파일에 남겨, 답을 못 받고 남아도 사용자의 다음 수정을 막지 않게 한다.
                _ = try await PlaceFillWrite.$isOn.withValue(true) {
                    try await repository.editPhotos([photoId: edits], confirmedCount: nil)
                }
            } catch is PhotoRepositoryError {
                // 지우는 중이거나, 없어졌거나, 사용자의 변경이 먼저 남아 있는 사진이다. 이 사진만 건너뛴다.
                continue
            } catch {
                return false
            }
        }
        return true
    }
}

/// 주소가 없다고 답한 사진과 그 자리. 앱을 다시 열어도 다시 묻지 않게 기기에 남긴다.
/// 위치를 바꾸면 자리가 달라져 다시 묻는다.
/// 좌표는 개인 정보라 자리 키를 이 기기만 아는 키로 HMAC한 값만 남긴다. 키 없이 해시만 두면 약 100m 칸을
/// 모두 대어 보아 되짚을 수 있다. 키는 Keychain에 이 기기 전용으로 두어 백업에 따라가지 않는다.
struct PlaceLookupMisses: Sendable {
    /// 소수 셋째 자리(약 100m)로 맞춘 자리. 같은 자리에서 찍은 사진은 한 번만 묻는다.
    /// 읍·면·동의 경계 근처에서는 100m 안에서도 이름이 바뀔 수 있지만, 그 차이보다 묻는 수를 줄이는 쪽이 낫다.
    struct Spot: Hashable, Sendable {
        let key: String

        init(_ coordinate: Coordinate) {
            key = String(format: "%.3f,%.3f", coordinate.lat, coordinate.lng)
        }
    }

    /// nil이면 앱의 기본 설정 저장소다. `UserDefaults`는 `Sendable`이 아니라 이름만 들고 쓸 때 연다.
    private let suiteName: String?
    private let key: String
    private let secret: SymmetricKey

    /// 앞의 버전이 남긴 기록의 이름. 평문 좌표나 키 없는 해시라 열 때 지운다.
    static let legacyKeys = ["placeLookupMisses"]

    static let standard: PlaceLookupMisses = {
        let misses = PlaceLookupMisses(suiteName: nil, key: "placeLookupMisses.v2", secret: DeviceSecret.load())
        misses.removeLegacy()
        return misses
    }()

    init(suiteName: String?, key: String, secret: SymmetricKey = SymmetricKey(size: .bits256)) {
        self.suiteName = suiteName
        self.key = key
        self.secret = secret
    }

    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    func contains(_ photoId: Photo.ID, at location: Coordinate) -> Bool {
        saved[photoId] == digest(of: Spot(location))
    }

    func insert(_ photoId: Photo.ID, at location: Coordinate) {
        var all = saved
        all[photoId] = digest(of: Spot(location))
        defaults.set(all, forKey: key)
    }

    /// 없어진 사진의 기록을 지운다. 휴지통에 있는 사진도 빠지는데, 꺼내면 한 번 더 물을 뿐이다.
    func keep(only photoIds: Set<Photo.ID>) {
        let all = saved
        let kept = all.filter { photoIds.contains($0.key) }
        if kept.count != all.count { defaults.set(kept, forKey: key) }
    }

    func removeLegacy() {
        Self.legacyKeys.filter { $0 != key }.forEach(defaults.removeObject(forKey:))
    }

    /// 기록된 사진 id. 테스트가 정리를 확인할 때 본다.
    var photoIds: Set<Photo.ID> { Set(saved.keys) }

    func digest(of spot: Spot) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(spot.key.utf8), using: secret).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
    }

    private var saved: [Photo.ID: String] {
        defaults.dictionary(forKey: key) as? [Photo.ID: String] ?? [:]
    }
}

/// `PlaceLookupMisses`의 키. 설치마다 무작위로 만들어 Keychain에 이 기기 전용으로 둔다.
/// 읽지도 만들지도 못하면 이번 실행에만 쓰는 키를 준다. 그러면 기록이 다음 실행에 맞지 않아 그 자리를 한 번 더 묻는다.
enum DeviceSecret {
    private static let service = "com.pcwadarong.chaenpics.placeLookupMisses"
    private static let account = "hmac-key"

    static func load() -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data, data.count == 32 {
            return SymmetricKey(data: data)
        }
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        SecItemDelete(query.filter { $0.key != kSecReturnData as String } as CFDictionary)
        SecItemAdd(attributes as CFDictionary, nil)
        return key
    }
}

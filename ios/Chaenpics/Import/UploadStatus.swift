import Foundation
import Network

/// 폰이 지금 어디로 인터넷에 닿는지. 와이파이를 기다리는 중과 올리는 중을 가르는 데만 쓴다.
struct NetworkPath: Equatable, Sendable {
    var isConnected: Bool
    /// 셀룰러로만 닿는다. 와이파이에서만 올리기면 백그라운드 세션이 PUT을 보내지 않고 기다린다.
    var isCellularOnly: Bool

    static let wifi = NetworkPath(isConnected: true, isCellularOnly: false)
    static let cellular = NetworkPath(isConnected: true, isCellularOnly: true)
    static let offline = NetworkPath(isConnected: false, isCellularOnly: false)

    init(isConnected: Bool, isCellularOnly: Bool) {
        self.isConnected = isConnected
        self.isCellularOnly = isCellularOnly
    }

    init(_ path: NWPath) {
        isConnected = path.status == .satisfied
        // 개인용 핫스폿은 와이파이로 잡힌다. iOS도 그때는 셀룰러로 보지 않고 보낸다.
        isCellularOnly = path.usesInterfaceType(.cellular)
            && !path.usesInterfaceType(.wifi) && !path.usesInterfaceType(.wiredEthernet)
    }
}

/// 큐에 남은 사진이 지금 어떤 처지인지. 화면 한 줄로 보인다.
enum UploadStatus: Equatable {
    /// 남은 사진이 없다.
    case idle
    case uploading(remaining: Int)
    /// 와이파이에서만 올리기라 셀룰러에서 기다린다. 와이파이에 붙으면 iOS가 이어 보낸다.
    case waitingForWifi(remaining: Int)
    case offline(remaining: Int)

    init(remaining: Int, wifiOnly: Bool, path: NetworkPath) {
        if remaining == 0 {
            self = .idle
        } else if !path.isConnected {
            self = .offline(remaining: remaining)
        } else if wifiOnly && path.isCellularOnly {
            self = .waitingForWifi(remaining: remaining)
        } else {
            self = .uploading(remaining: remaining)
        }
    }

    var text: String {
        switch self {
        case .idle: "남은 사진이 없어요"
        case let .uploading(remaining): "올리는 중 · 남은 \(remaining.photoCountText)"
        case let .waitingForWifi(remaining): "와이파이를 기다리는 중 · 남은 \(remaining.photoCountText)"
        case let .offline(remaining): "인터넷 연결을 기다리는 중 · 남은 \(remaining.photoCountText)"
        }
    }
}

/// 네트워크가 바뀔 때마다 `path`를 고친다. 화면이 떠 있는 동안만 쓴다.
@MainActor
@Observable
final class NetworkPathWatch {
    private(set) var path = NetworkPath.wifi
    @ObservationIgnored private let monitor = NWPathMonitor()

    /// 시뮬레이터는 셀룰러에 붙지 않는다. 테스트는 `fixed`로 정한 길을 그대로 쓴다.
    init(fixed: NetworkPath) {
        path = fixed
    }

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let next = NetworkPath(path)
            Task { @MainActor in self?.path = next }
        }
        monitor.start(queue: DispatchQueue(label: "network-path-watch"))
    }

    isolated deinit { monitor.cancel() }
}

extension UploadFailure {
    /// 실패한 사진 옆에 보이는 이유. 결과부터 짧게.
    var text: String {
        switch self {
        case .libraryUnreadable: "사진 앱에서 원본을 꺼내지 못했어요. iCloud에만 있는 사진일 수 있어요"
        case .thumbnailNotWritten: "작은 사진을 만들지 못했어요. 폰 저장 공간을 확인해 주세요"
        case .unreachable: "서버에 닿지 못했어요"
        case .fileChanged: "올린 파일이 폰의 원본과 달랐어요. 다시 꺼내서 올려요"
        case .purging: "같은 사진을 휴지통에서 지우는 중이에요. 끝난 뒤 다시 올려요"
        case let .rejected(status, code): "서버가 받지 않았어요 (\(status) \(code))"
        }
    }
}

extension NotUploadable {
    var text: String {
        switch self {
        case .multipleOriginals: "원본 파일이 둘이라 어느 쪽인지 정할 수 없어요"
        case .sameNamedResources: "이름이 같은 파일이 둘이라 어느 쪽인지 알 수 없어요"
        case .missingOriginal: "사진 앱에 고친 버전만 있고 원본이 없어요"
        case .assetGone: "사진 앱에서 지워졌거나 접근할 수 없게 됐어요"
        case .undecodable: "사진을 열지 못해 작은 사진을 만들 수 없어요"
        case .recordedWithoutLiveVideo: "같은 사진이 영상 없이 이미 있어 영상을 붙이지 못했어요"
        case .liveVideoErased: "라이브를 끈 사진이라 영상이 이미 지워졌어요. 다시 올려도 붙지 않아요"
        case .recordedOutsideBundle: "RAW와 JPEG 중 하나가 이미 따로 있어 둘을 묶지 못했어요"
        case .bundleMismatch: "같은 묶음 번호에 다른 사진이 있다고 서버가 받지 않았어요"
        case .keepsMismatching: "다시 꺼내 올려도 서버의 파일과 계속 달라요"
        }
    }
}

extension [UploadItem] {
    /// "올릴 수 없는 사진" 칸의 설명. RAW 묶음은 한 장이 서버에 있으면 새 사진 세기가 사진 앱 id로 빼서,
    /// 치우면 남은 한 장을 올릴 길이 없다. 다시 세게 해도 서버의 번호가 그대로라 같은 이유로 멈춘다.
    var stoppedExplanation: String {
        let base = "사진 앱의 사진은 그대로예요. 치우면 새 사진으로 다시 세요"
        guard contains(where: { $0.bundleId != nil }) else { return base }
        return base + ". RAW와 함께 찍은 사진은 한 장이 서버에 있으면 다시 세지 않아, 치우면 남은 한 장은 올리지 않아요"
    }
}

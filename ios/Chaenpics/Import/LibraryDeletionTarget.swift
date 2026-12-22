import Foundation

/// 사진 앱에서 지울 사진과 지우지 않을 사진. 방금 받은 서버 목록과 사진 앱, 업로드 큐로 가른다.
///
/// 업로드 큐의 "올림 확인"만 믿지 않는다. 올린 뒤 앱 휴지통에서 완전히 지운 사진도 큐에는 올림 확인으로 남는다.
/// 지금 서버의 휴지통 밖 목록에 같은 사진 앱 id와 같은 원본 해시의 사진이 있어야 지운다.
/// RAW와 함께 찍은 사진은 서버에 두 장(JPEG, RAW)이라 둘 다 있어야 한다.
struct LibraryDeletionTarget: Hashable, Sendable {
    /// 지울 사진. 확인한 순서 그대로다.
    let assets: [LibraryAsset]
    /// 지우지 않을 사진과 그 이유. 사진 앱에 이미 없는 사진은 세지 않는다.
    let kept: [LibraryAsset.ID: KeepReason]

    var ids: [LibraryAsset.ID] { assets.map(\.id) }

    enum KeepReason: Int, Hashable, Sendable, CaseIterable, Comparable {
        /// 올림 확인 전이다. 올리는 중, 실패, 올릴 수 없음, 서버에 있다고 보고 꺼내지 않은 사진.
        /// 꺼내지 않은 사진은 폰의 원본 해시를 몰라 서버의 원본과 같은지 견줄 수 없다.
        case notUploaded
        /// 짝을 알아보지 못한 RAW처럼 올리지 않은 파일이 있다. 사진 앱에서 지우면 그 파일을 잃는다.
        case partlyUploaded
        /// 사진 앱에서 고쳤다. 서버에는 고치기 전 원본만 있다.
        case edited
        /// 연속 촬영 사진이다. 대표 한 장만 올렸다.
        case burst
        /// 사진 앱이 원본 파일 목록을 주지 않아 고쳤는지 모른다.
        case filesUnknown
        /// 앱 휴지통에 있다. 30일 뒤 서버에서 지워진다.
        case inAppTrash
        /// 서버에 없거나 원본 해시가 다르다.
        case notOnServer
        /// 라이브 포토인데 서버에 영상이 없다.
        case liveVideoMissing
        /// RAW와 함께 찍은 사진인데 RAW 쪽 사진이 서버에 없다(완전히 지웠거나 휴지통에 있다).
        case rawMissing

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// 방금 서버에서 받은 목록 중 가르는 데 쓰는 것.
    struct Server: Sendable {
        /// 휴지통 밖의 사진.
        let photos: [Photo]
        /// 휴지통에 있는 사진의 사진 앱 id.
        let trashedAssetIds: Set<LibraryAsset.ID>

        /// 보내지 못한 휴지통 변경이 걸린 사진을 휴지통에 있는 것으로 본다. 나중에 보내지면 휴지통에 들어가 30일 뒤 지워진다.
        func trashing(_ photoIds: Set<Photo.ID>) -> Server {
            let trashing = photos.filter { photoIds.contains($0.id) }
            return Server(
                photos: photos.filter { !photoIds.contains($0.id) },
                trashedAssetIds: trashedAssetIds.union(trashing.compactMap(\.sourceAssetId))
            )
        }

        /// 보내지 못한 라이브 끄기가 걸린 사진을 영상이 없는 것으로 본다. 나중에 보내지면 30일 뒤 영상이 지워진다.
        func turningLiveOff(_ photoIds: Set<Photo.ID>) -> Server {
            Server(
                photos: photos.map { photo in
                    guard photoIds.contains(photo.id) else { return photo }
                    var off = photo
                    off.kind = .photo
                    off.liveVideoKey = nil
                    return off
                },
                trashedAssetIds: trashedAssetIds
            )
        }
    }

    /// - Parameters:
    ///   - ids: 지울지 볼 사진. 이 순서를 지킨다.
    ///   - items: 업로드 큐.
    ///   - library: 사진 앱에 지금 있는 것. `PhotoLibrarySource.assets(ids:)`의 답이라 지워진 사진은 없다.
    ///   - cautions: 사진 앱에서 지우면 잃는 것이 있는 사진(`PhotoLibrarySource.deletionCautions`).
    ///   - server: 방금 받은 서버 목록. 받아 둔 목록을 쓰면 그사이 완전히 지운 사진을 있다고 본다.
    init(
        ids: [LibraryAsset.ID], items: [UploadItem], library: [LibraryAsset],
        cautions: [LibraryAsset.ID: LibraryCaution] = [:], server: Server
    ) {
        let items = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let inLibrary = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let onServer = Dictionary(grouping: server.photos.filter { $0.sourceAssetId != nil }) { $0.sourceAssetId! }
        var assets: [LibraryAsset] = []
        var kept: [LibraryAsset.ID: KeepReason] = [:]
        var seen: Set<LibraryAsset.ID> = []
        for id in ids where seen.insert(id).inserted {
            guard let asset = inLibrary[id] else { continue }
            let reason = Self.reason(
                asset: asset, item: items[id], caution: cautions[id], photos: onServer[id] ?? [], isTrashed: server.trashedAssetIds.contains(id)
            )
            if let reason { kept[id] = reason } else { assets.append(asset) }
        }
        self.assets = assets
        self.kept = kept
    }

    /// 지우면 안 되는 까닭. nil이면 지워도 된다.
    private static func reason(
        asset: LibraryAsset, item: UploadItem?, caution: LibraryCaution?, photos: [Photo], isTrashed: Bool
    ) -> KeepReason? {
        guard let item, case let .recorded(recorded) = item.state else { return .notUploaded }
        guard recorded.leftOut.isEmpty else { return .partlyUploaded }
        switch caution {
        // 고친 모습은 서버에 없어, 지우면 최근 삭제된 항목의 30일이 지난 뒤 되돌릴 수 없다.
        case .edited: return .edited
        // 대표 한 장을 지우면 묶음 전체가 지워지는지 실기에서 확인하기 전까지 뺀다.
        case .burst: return .burst
        case .filesUnknown: return .filesUnknown
        case .pairedVideo, nil: break
        }
        // 휴지통 표시는 올릴 때 본 값이라 그 뒤에 복구했을 수 있다. 서버의 지금 목록으로 가른다.
        guard let photo = photos.first(where: { $0.sha256.lowercased() == recorded.sha256.lowercased() }) else {
            return isTrashed ? .inAppTrash : .notOnServer
        }
        // 사진 앱에서 라이브를 켜고 끄면 종류가 바뀐다. 올릴 때, 지금, 서버 중 하나라도 라이브면 영상까지 있어야 한다.
        // 앱에서 라이브를 끄면 서버의 종류도 사진이 되므로, 폰에 영상 파일이 있는지도 본다.
        let isLive = caution == .pairedVideo || asset.kind == .live || item.asset.kind == .live || photo.kind == .live
        guard !isLive || photo.hasLiveVideo else { return .liveVideoMissing }
        // RAW와 JPEG는 서버에서 따로 휴지통에 가고 따로 비워진다. JPEG만 보고 지우면 RAW가 없는데 폰의 사진이 지워진다.
        if let raw = recorded.raw, !photos.contains(where: { $0.sha256.lowercased() == raw.sha256.lowercased() }) {
            return isTrashed ? .inAppTrash : .rawMissing
        }
        return nil
    }
}

/// 시트에 보이는 글.
extension LibraryDeletionTarget {
    /// 지우지 않을 사진을 이유마다 센 줄. 정해 둔 순서로.
    var keptRows: [(reason: KeepReason, count: Int)] {
        let counts = Dictionary(grouping: kept.values, by: \.self).mapValues(\.count)
        return KeepReason.allCases.compactMap { reason in counts[reason].map { (reason, $0) } }
    }
}

extension LibraryDeletionTarget.KeepReason {
    var text: String {
        switch self {
        case .notUploaded: "올림 확인 전"
        case .partlyUploaded: "함께 찍은 파일을 올리지 않음"
        case .edited: "사진 앱에서 고친 사진"
        case .burst: "연속 촬영 사진"
        case .filesUnknown: "사진 앱에서 원본 파일을 읽지 못함"
        case .inAppTrash: "앱 휴지통에 있음"
        case .notOnServer: "서버에서 같은 사진을 찾지 못함"
        case .liveVideoMissing: "라이브 포토 영상이 서버에 없음"
        case .rawMissing: "RAW가 서버에 없음"
        }
    }
}

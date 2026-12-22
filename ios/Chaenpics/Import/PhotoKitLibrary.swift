import Foundation
import ImageIO
import Photos
import UIKit

/// 실제 사진 앱. 읽기 권한(`readWrite`)을 쓰지만 쓰는 API는 부르지 않는다.
/// `addOnly`로는 사진을 읽을 수 없고, 사진 앱에서 지우기(`PhotoKitEraser`)도 같은 권한을 쓴다.
struct PhotoKitLibrary: PhotoLibrarySource {
    func access() async -> LibraryAccess { Self.access(PHPhotoLibrary.authorizationStatus(for: .readWrite)) }

    func requestAccess() async -> LibraryAccess {
        Self.access(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    func assets(takenIn period: DateInterval) async throws -> [LibraryAsset] {
        try await checkAccess()
        let options = Self.fetchOptions()
        // `LibraryAsset.isTaken(in:)`과 같은 규칙. 끝은 포함하지 않는다.
        options.predicate = NSPredicate(
            format: "creationDate >= %@ AND creationDate < %@", period.start as NSDate, period.end as NSDate
        )
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        var assets: [LibraryAsset] = []
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
            if let read = Self.asset(asset) { assets.append(read) }
        }
        return assets
    }

    func assets(ids: [LibraryAsset.ID]) async throws -> [LibraryAsset] {
        try await checkAccess()
        var byId: [LibraryAsset.ID: LibraryAsset] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: Self.fetchOptions()).enumerateObjects { asset, _, _ in
            if let read = Self.asset(asset) { byId[read.id] = read }
        }
        return ids.compactMap { byId[$0] }
    }

    func resources(of id: LibraryAsset.ID) async throws -> [LibraryResource] {
        let asset = try await fetch(id)
        return PHAssetResource.assetResources(for: asset).compactMap { resource in
            Self.role(of: resource.type).map {
                LibraryResource(role: $0, fileName: resource.originalFilename, uti: resource.uniformTypeIdentifier)
            }
        }
    }

    func write(_ resource: LibraryResource, of id: LibraryAsset.ID, to url: URL) async throws {
        let asset = try await fetch(id)
        let match = try Self.match(
            resource, in: PHAssetResource.assetResources(for: asset), of: id,
            role: { Self.role(of: $0.type) }, fileName: \.originalFilename
        )
        let options = PHAssetResourceRequestOptions()
        // "iPhone 저장 공간 최적화"를 켜면 원본이 iCloud에만 있다.
        options.isNetworkAccessAllowed = true
        // 사진 앱이 원본을 파일로 바로 쓴다. 큰 동영상도 메모리에 다 올리지 않는다.
        // 이 호출은 중간에 멈출 수 없어서, 취소해도 지금 쓰는 파일 하나는 끝까지 쓴다.
        try await PHAssetResourceManager.default().writeData(for: match, toFile: url, options: options)
    }

    func deletionCautions(of ids: [LibraryAsset.ID]) async throws -> [LibraryAsset.ID: LibraryCaution] {
        try await checkAccess()
        var cautions: [LibraryAsset.ID: LibraryCaution] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: Self.fetchOptions()).enumerateObjects { asset, _, _ in
            let types = PHAssetResource.assetResources(for: asset).map(\.type)
            if let caution = Self.caution(burstIdentifier: asset.burstIdentifier, resourceTypes: types) {
                cautions[asset.localIdentifier] = caution
            }
        }
        return cautions
    }

    func filmScanItems(of assets: [LibraryAsset]) async throws -> [FilmScanBatch.Item] {
        try await checkAccess()
        var items: [FilmScanBatch.Item] = []
        for asset in assets {
            try Task.checkCancellation()
            guard let phAsset = PHAsset.fetchAssets(withLocalIdentifiers: [asset.id], options: Self.fetchOptions()).firstObject,
                  let data = await Self.originalData(of: phAsset)
            else { continue }
            let name = PHAssetResource.assetResources(for: phAsset).first { $0.type == .photo }?.originalFilename ?? ""
            items.append(FilmScanBatch.Item(asset: asset, fileName: name, original: CGImageSourceCreateWithData(data as CFData, nil)))
        }
        return items
    }

    func thumbnail(of id: LibraryAsset.ID, side: CGFloat) async -> UIImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: Self.fetchOptions()).firstObject else { return nil }
        let options = PHImageRequestOptions()
        // 한 번만 답한다. 흐린 그림을 먼저 주는 방식이면 이어 받기를 두 번 부른다.
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let size = CGSize(width: side * 3, height: side * 3)
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }

    /// 사진 앱에서 고치기 전의 원본 파일. iCloud에만 있으면 받지 않고 nil이다. 필름으로 묶지 않을 뿐이다.
    private static func originalData(of asset: PHAsset) async -> Data? {
        let options = PHImageRequestOptions()
        options.version = .original
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = false
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
    }

    // MARK: 규칙

    /// 사진 앱에서 지우면 잃는 것이 있는지. 모르면 지우지 않는 쪽으로 본다.
    /// - 연속 촬영은 `representsBurst`가 아니라 `burstIdentifier`로 본다. `representsBurst`는 대표 한 장만 참이라 묶음의 다른 장을 놓친다.
    /// - 원본 파일 목록이 비면 고쳤는지 알 수 없다. 고치지 않은 사진으로 보지 않는다.
    static func caution(burstIdentifier: String?, resourceTypes: [PHAssetResourceType]) -> LibraryCaution? {
        if burstIdentifier != nil { return .burst }
        if resourceTypes.isEmpty { return .filesUnknown }
        if resourceTypes.contains(where: isEdit) { return .edited }
        if resourceTypes.contains(.pairedVideo) { return .pairedVideo }
        return nil
    }

    /// 사진 앱에서 고치면 생기는 파일. 되돌리기를 누르면 사라진다.
    static func isEdit(_ type: PHAssetResourceType) -> Bool {
        switch type {
        case .fullSizePhoto, .fullSizeVideo, .fullSizePairedVideo, .adjustmentData,
             .adjustmentBasePhoto, .adjustmentBaseVideo, .adjustmentBasePairedVideo: true
        default: false
        }
    }

    static func access(_ status: PHAuthorizationStatus) -> LibraryAccess {
        switch status {
        case .notDetermined: .notDetermined
        case .authorized: .authorized
        case .limited: .limited
        case .denied, .restricted: .denied
        @unknown default: .denied
        }
    }

    /// 오디오처럼 사진도 동영상도 아닌 것은 가져오지 않는다.
    static func kind(mediaType: PHAssetMediaType, subtypes: PHAssetMediaSubtype) -> Photo.Kind? {
        switch mediaType {
        case .image:
            if subtypes.contains(.photoLive) { return .live }
            if subtypes.contains(.photoScreenshot) { return .screenshot }
            return .photo
        case .video:
            return subtypes.contains(.videoScreenRecording) ? .screenRecording : .video
        default:
            return nil
        }
    }

    /// 찍은 그대로의 파일만 고른다. 사진 앱에서 고친 버전(`fullSize*`), 고친 내용, 미리보기는 뺀다.
    /// 라이브를 끈 사진도 영상 파일이 남아 있으면 같이 꺼낸다. 버리면 되살릴 수 없다.
    static func role(of type: PHAssetResourceType) -> LibraryResource.Role? {
        switch type {
        case .photo, .video: .original
        case .alternatePhoto: .alternate
        case .pairedVideo: .pairedVideo
        default: nil
        }
    }

    /// `write`가 꺼낼 파일을 역할과 원래 이름으로 찾는다. 목록을 받은 뒤 사진 앱에서 바뀌었을 수도 있어서
    /// `LibraryReader`의 검사와 별개로 다시 막는다. 같은 것이 둘이면 어느 쪽을 꺼냈는지 알 수 없다.
    static func match<Candidate>(
        _ resource: LibraryResource, in candidates: [Candidate], of id: LibraryAsset.ID,
        role: (Candidate) -> LibraryResource.Role?, fileName: (Candidate) -> String
    ) throws -> Candidate {
        let matches = candidates.filter { role($0) == resource.role && fileName($0) == resource.fileName }
        guard matches.count <= 1 else { throw LibraryReadError.sameNamedResources(id) }
        guard let match = matches.first else { throw LibraryReadError.missingOriginal(id) }
        return match
    }

    // MARK: 읽기

    /// 공유 앨범이나 다른 사람의 사진은 빼고 내 보관함만.
    private static func fetchOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeAssetSourceTypes = [.typeUserLibrary]
        return options
    }

    private static func asset(_ asset: PHAsset) -> LibraryAsset? {
        guard let kind = kind(mediaType: asset.mediaType, subtypes: asset.mediaSubtypes) else { return nil }
        return LibraryAsset(
            id: asset.localIdentifier, kind: kind, takenAt: asset.creationDate,
            width: asset.pixelWidth, height: asset.pixelHeight,
            duration: asset.mediaType == .video ? .milliseconds(Int((asset.duration * 1000).rounded())) : nil,
            location: asset.location.map { Coordinate(lat: $0.coordinate.latitude, lng: $0.coordinate.longitude) }
        )
    }

    /// 권한이 없으면 사진 앱은 빈 목록을 준다. "새 사진 없음"으로 읽히지 않게 먼저 막는다.
    private func checkAccess() async throws {
        guard await access().canRead else { throw LibraryReadError.noAccess }
    }

    private func fetch(_ id: LibraryAsset.ID) async throws -> PHAsset {
        try await checkAccess()
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: Self.fetchOptions()).firstObject else {
            throw LibraryReadError.assetGone(id)
        }
        return asset
    }
}

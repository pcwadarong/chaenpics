import Foundation

/// 이미 가져온 사진. 사진 앱의 id와 원본 해시 둘 중 하나라도 같으면 다시 가져오지 않는다.
struct KnownOriginals: Sendable {
    private var assetIds: Set<LibraryAsset.ID>
    private var hashes: Set<String>

    init(assetIds: Set<LibraryAsset.ID> = [], hashes: Set<String> = []) {
        self.assetIds = assetIds
        self.hashes = Set(hashes.map { $0.lowercased() })
    }

    init(photos: [Photo]) {
        self.init(assetIds: Set(photos.compactMap(\.sourceAssetId)), hashes: Set(photos.map(\.sha256)))
    }

    func contains(assetId: LibraryAsset.ID) -> Bool { assetIds.contains(assetId) }
    func contains(hash: String) -> Bool { hashes.contains(hash.lowercased()) }

    mutating func insert(assetId: LibraryAsset.ID, hash: String) {
        assetIds.insert(assetId)
        hashes.insert(hash.lowercased())
    }
}

/// 사진 앱에서 꺼내 기기에 쓴 원본 파일 하나.
struct ReadFile: Hashable, Sendable {
    let role: LibraryResource.Role
    let url: URL
    let sha256: String
    /// 서버가 R2의 원본과 견준다. `sha256`과 같은 바이트에서 계산했다.
    let md5: String
    let bytes: Int
    /// 사진 앱에 남은 원래 이름. 기기에 쓴 파일의 이름과는 다르다.
    let fileName: String
    let uti: String
}

enum LibraryRead: Sendable {
    /// 새 사진. 파일은 `ReadAsset.folder`에 있고, 올린 뒤 지우는 건 부르는 쪽이 한다.
    case read(ReadAsset)
    /// 같은 사진 앱 id를 이미 가져왔다. 파일을 꺼내지 않았다.
    case alreadyImported
    /// 사진 앱 id는 처음이지만 원본 바이트가 이미 있는 사진과 같다. 꺼낸 파일은 지웠다.
    case duplicate(DuplicateOriginal)
}

/// 원본 해시만 같은 사진. 라이브 영상이나 RAW 짝은 꺼내지 않고 버렸다.
struct DuplicateOriginal: Sendable, Equatable {
    let sha256: String
    /// 꺼내지 않은 짝 파일. 이미 있는 사진에 이 파일까지 있는지는 확인하지 않았다.
    /// 비어 있지 않으면 사진 앱의 이 사진은 다 보관됐다고 볼 수 없다.
    let unreadCompanions: [LibraryResource]
}

struct ReadAsset: Sendable {
    let asset: LibraryAsset
    /// 이 사진의 파일만 든 폴더.
    let folder: URL
    /// 서버의 원본이 될 파일이 맨 앞이다. RAW와 함께 찍은 사진이면 JPEG 쪽이고, RAW는 여기 없다.
    let files: [ReadFile]
    /// RAW와 함께 찍은 사진의 RAW. 서버에 사진 한 장으로 따로 올리고 JPEG와 같은 묶음 번호로 묶는다.
    var raw: ReadFile? = nil

    var original: ReadFile { files[0] }
}

/// 사진 앱의 원본을 한 장씩 꺼내 해시를 계산한다. 사진 앱의 파일은 읽기만 한다.
struct LibraryReader: Sendable {
    let source: any PhotoLibrarySource
    /// 꺼낸 파일을 둘 곳. 사진마다 하위 폴더를 하나 만든다.
    let directory: URL

    /// `known`에 이번에 읽은 사진을 더한다. 한 번에 고른 사진 중 바이트가 같은 것도 한 장만 남는다.
    func read(_ asset: LibraryAsset, known: inout KnownOriginals) async throws -> LibraryRead {
        if known.contains(assetId: asset.id) { return .alreadyImported }
        try Task.checkCancellation()

        let resources = try await source.resources(of: asset.id)
        // `write`는 역할과 원래 이름으로 파일을 찾는다. 둘이 겹치면 한쪽을 두 번 꺼내고 다른 쪽은 사라진다.
        if resources.indices.contains(where: { index in
            resources[..<index].contains { $0.role == resources[index].role && $0.fileName == resources[index].fileName }
        }) {
            throw LibraryReadError.sameNamedResources(asset.id)
        }
        let originals = resources.filter { $0.role == .original }
        guard let original = originals.first else { throw LibraryReadError.missingOriginal(asset.id) }
        // 하나를 짝으로 돌리면 어느 쪽 해시가 사진의 해시인지가 사진 앱이 주는 순서에 달린다.
        guard originals.count == 1 else { throw LibraryReadError.multipleOriginals(asset.id) }
        // RAW와 함께 찍었으면 사진 앱이 RAW를 원본으로 두었어도 JPEG를 먼저 읽는다. 묶음의 표지이고, 중복도 JPEG로 가른다.
        let pair = LibraryResource.rawPair(in: resources)
        let main = pair?.picture ?? original
        let others = resources.filter { $0 != main && $0 != pair?.raw }

        let folder = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            // 중복이면 나머지 파일(라이브 포토의 영상 등)은 꺼내지 않는다.
            let first = try await write(main, index: 0, of: asset.id, in: folder)
            if known.contains(hash: first.sha256) {
                try FileManager.default.removeItem(at: folder)
                return .duplicate(DuplicateOriginal(sha256: first.sha256, unreadCompanions: others + (pair.map { [$0.raw] } ?? [])))
            }
            var files = [first]
            for (offset, resource) in others.enumerated() {
                try Task.checkCancellation()
                files.append(try await write(resource, index: offset + 1, of: asset.id, in: folder))
            }
            var raw: ReadFile?
            if let pair {
                try Task.checkCancellation()
                raw = try await write(pair.raw, index: files.count, of: asset.id, in: folder)
            }
            known.insert(assetId: asset.id, hash: first.sha256)
            return .read(ReadAsset(asset: asset, folder: folder, files: files, raw: raw))
        } catch {
            // 반쯤 꺼낸 파일을 남기면 다음에 올릴 때 섞일 수 있다.
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// 사진 앱의 이름은 겹치거나 "/"가 들어 있을 수 있어서, 기기에는 순번과 확장자로만 쓴다.
    private func write(_ resource: LibraryResource, index: Int, of id: LibraryAsset.ID, in folder: URL) async throws -> ReadFile {
        let fileExtension = (resource.fileName as NSString).pathExtension.lowercased()
        let url = folder.appending(path: fileExtension.isEmpty ? "\(index)" : "\(index).\(fileExtension)")
        try await source.write(resource, of: id, to: url)
        let bytes = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        let digests = try FileDigest.digests(of: url)
        return ReadFile(
            role: resource.role, url: url, sha256: digests.sha256, md5: digests.md5, bytes: bytes,
            fileName: resource.fileName, uti: resource.uti
        )
    }
}

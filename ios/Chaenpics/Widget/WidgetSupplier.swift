import CryptoKit
import UIKit

/// 위젯이 네트워크 없이 쓸 썸네일과 목록을 공유 폴더에 미리 써 둔다. 원본은 읽지 않는다.
/// 지우는 것은 공유 폴더의 위젯 썸네일뿐이고, 사진과 서버 데이터는 건드리지 않는다.
struct WidgetSupplier: Sendable {
    /// 가장 큰 아이폰의 작은 위젯(170pt)을 3배로 그린 크기. 시안의 위젯은 두 크기 모두 사진 칸이 정사각형이다.
    static let thumbnailSide = 510
    /// 한 장에 50KB 안팎이라 400장쯤 들어간다.
    static let defaultByteLimit = 20 * 1024 * 1024

    let repository: any PhotoRepository
    let store: WidgetStore
    /// 썸네일 폴더 전체의 상한. 목록이 가리키는 썸네일이 넘치면 뒤쪽 사진을 목록에서 뺀다.
    var byteLimit = Self.defaultByteLimit
    /// 아직 없는 썸네일을 저장소에서 받을지. 업로드처럼 와이파이에서만 받게 할 때 끈다. 꺼도 이미 쓴 썸네일은 쓴다.
    var fetchesNewThumbnails = true

    /// 목록을 새로 쓰고 쓴 값을 돌려준다. 사진 목록을 읽지 못하면 아무것도 쓰지 않아 위젯은 전에 쓴 목록을 그대로 쓴다.
    /// 썸네일 한 장을 받지 못하면 그 사진만 뺀다.
    @discardableResult
    func refresh(now: Date = .now, timeZone: TimeZone = .current) async throws -> WidgetFeeds {
        let builder = WidgetFeedBuilder(
            folders: try await repository.folders(),
            photos: try await repository.allPhotos(),
            tags: try await repository.tags(),
            photoTags: try await repository.photoTags(),
            memos: try await repository.memos(),
            similarGroups: try await repository.similarGroups(),
            similarMembers: try await repository.similarMembers(),
            hiddenTagIds: Set(try await repository.dismissedSuggestions().filter { $0.kind == .hiddenPerson }.map(\.targetId))
        )
        let today = now.addingTimeInterval(TimeInterval(timeZone.secondsFromGMT(for: now))).gmtDay
        let drafts = builder.drafts(today: today)
        let folderNames = Dictionary(uniqueKeysWithValues: builder.folders.map { ($0.id, $0.name) })
        try FileManager.default.createDirectory(at: store.thumbnailsURL, withIntermediateDirectories: true)

        // 고른 곳마다 앞의 사진부터 번갈아 채운다. 상한에 닿아도 어느 곳이 통째로 비지 않는다.
        var prepared: [Photo.ID: WidgetPhoto] = [:]
        var tried: Set<Photo.ID> = []
        var usedBytes = 0
        let queues = drafts.map { $0.onThisDay + $0.picks }
        for index in 0..<(queues.map(\.count).max() ?? 0) {
            for queue in queues where index < queue.count && !tried.contains(queue[index].id) {
                try Task.checkCancellation()
                let photo = queue[index]
                tried.insert(photo.id)
                guard let name = await thumbnail(of: photo, usedBytes: &usedBytes) else { continue }
                prepared[photo.id] = WidgetPhoto(
                    photoId: photo.id,
                    thumbnail: name,
                    day: photo.localDay(of: photo.takenAt),
                    folderName: folderNames[photo.folderId] ?? "",
                    memo: builder.memoLine(of: photo.id),
                    film: photo.filmText
                )
            }
        }

        let feeds = WidgetFeeds(
            version: WidgetFeeds.currentVersion,
            generatedAt: now,
            day: today,
            feeds: drafts.map { draft in
                WidgetFeed(
                    source: draft.source,
                    title: draft.title,
                    onThisDay: draft.onThisDay.compactMap { prepared[$0.id] },
                    picks: draft.picks.compactMap { prepared[$0.id] },
                    choiceTitle: draft.choiceTitle
                )
            }
        )
        try WidgetStore.encoder.encode(feeds).write(to: store.feedsURL, options: .atomic)
        try removeOldThumbnails(keeping: Set(prepared.values.map(\.thumbnail)))
        return feeds
    }

    /// 사진 id를 그대로 파일 이름으로 쓰면 서버 id에 어떤 글자가 올지 몰라 해시로 바꾼다.
    static func thumbnailName(of photoId: Photo.ID) -> String {
        SHA256.hash(data: Data(photoId.utf8)).map { String(format: "%02x", $0) }.joined() + ".jpg"
    }

    /// 편집을 입혀 그리는 사진은 `{사진 id 해시}-{edit_json 해시}.jpg`다. 이름이 편집을 따라 바뀌어야 편집하거나 원래대로 한 뒤
    /// 이미 있는 옛 그림을 쓰지 않고 다시 그린다. 편집이 없거나 앱이 모르는 편집이면(원본으로 보인다) 지금처럼 사진 id만 쓴다.
    static func thumbnailName(of photo: Photo) -> String {
        guard photo.drawsEdit, let editJson = photo.editJson else { return thumbnailName(of: photo.id) }
        return PhotoFileCache.editedFileName(of: photo.id, editJson: editJson)
    }

    /// 이미 있으면 다시 그리지 않고 쓴 시각만 새로 한다. 상한을 넘거나 받지 못하면 nil이다.
    private func thumbnail(of photo: Photo, usedBytes: inout Int) async -> String? {
        let name = Self.thumbnailName(of: photo)
        let url = store.thumbnailURL(name)
        let fileManager = FileManager.default
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            guard usedBytes + size <= byteLimit else { return nil }
            try? fileManager.setAttributes([.modificationDate: Date.now], ofItemAtPath: url.path(percentEncoded: false))
            usedBytes += size
            return name
        }
        guard fetchesNewThumbnails else { return nil }
        // 1600px 썸네일을 줄인다. 512px는 3:2 사진의 짧은 변이 341px이라 정사각형으로 자르면 흐려진다.
        // 편집한 사진은 편집을 입힌 뒤 가운데를 자른다(docs/PHOTO_EDIT.md 2절 "위젯").
        guard let image = try? await repository.editedThumbnail(for: photo.id, editJson: photo.editJson, size: .large),
              let data = Self.squareJPEG(image),
              usedBytes + data.count <= byteLimit,
              (try? data.write(to: url, options: .atomic)) != nil
        else { return nil }
        usedBytes += data.count
        return name
    }

    /// 가운데를 정사각형으로 자른다.
    static func squareJPEG(_ image: UIImage) -> Data? {
        let width = image.size.width * image.scale
        let height = image.size.height * image.scale
        guard width > 0, height > 0 else { return nil }
        let side = CGFloat(thumbnailSide)
        let scale = side / min(width, height)
        let drawn = CGSize(width: width * scale, height: height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).jpegData(
            withCompressionQuality: 0.8
        ) { _ in
            image.draw(in: CGRect(origin: CGPoint(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2), size: drawn))
        }
    }

    /// 목록이 가리키지 않는 썸네일을 오래 안 쓴 것부터 지워 상한 아래로 맞춘다. 상한 안이면 남겨서, 새 목록을 받기 전의
    /// 위젯이 이전 사진을 그릴 수 있게 한다. 썸네일 폴더 안의 `.jpg`만 지운다.
    private func removeOldThumbnails(keeping names: Set<String>) throws {
        let fileManager = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let files = try fileManager.contentsOfDirectory(at: store.thumbnailsURL, includingPropertiesForKeys: Array(keys))
            .compactMap { url -> (url: URL, size: Int, usedAt: Date)? in
                guard url.pathExtension == "jpg",
                      let values = try? url.resourceValues(forKeys: keys),
                      values.isRegularFile == true
                else { return nil }
                return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
            }
        var total = files.reduce(0) { $0 + $1.size }
        let removable = files
            .filter { !names.contains($0.url.lastPathComponent) }
            .sorted { ($0.usedAt, $0.url.lastPathComponent) < ($1.usedAt, $1.url.lastPathComponent) }
        for file in removable where total > byteLimit {
            try fileManager.removeItem(at: file.url)
            total -= file.size
        }
    }
}

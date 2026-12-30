import CryptoKit
import UIKit

/// 위젯이 네트워크 없이 쓸 썸네일과 목록을 공유 폴더에 미리 써 둔다. 원본은 읽지 않는다.
/// 지우는 것은 공유 폴더의 위젯 썸네일뿐이고, 사진과 서버 데이터는 건드리지 않는다.
struct WidgetSupplier: Sendable {
    /// 가장 큰 아이폰의 작은 위젯(170pt)을 3배로 그린 크기.
    static let thumbnailSide = 510
    /// 가장 큰 아이폰의 중간 위젯(364×170pt)을 3배로 그린 크기. 정사각형을 늘리면 흐리고 위아래가 많이 잘린다.
    static let wideSize = CGSize(width: 1092, height: 510)
    /// 한 장에 정사각형 50KB, 가로 100KB 안팎이라 400장쯤 들어간다. 가로 썸네일을 더하기 전(20MB)과 같은 장 수다.
    static let defaultByteLimit = 60 * 1024 * 1024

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
            similarGroups: try await repository.similarGroups(),
            similarMembers: try await repository.similarMembers(),
            hiddenTagIds: Set(try await repository.dismissedSuggestions().filter { $0.kind == .hiddenPerson }.map(\.targetId))
        )
        let today = now.addingTimeInterval(TimeInterval(timeZone.secondsFromGMT(for: now))).gmtDay
        let drafts = builder.drafts(today: today)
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
                prepared[photo.id] = WidgetPhoto(photoId: photo.id, thumbnail: name, day: photo.localDay(of: photo.takenAt))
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
        try removeOldThumbnails(keeping: Set(prepared.values.flatMap { [$0.thumbnail, WidgetStore.wideName(of: $0.thumbnail)] }))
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

    /// 정사각형과 가로 썸네일을 한 쌍으로 쓰고 정사각형의 이름을 돌려준다. 둘 다 있으면 다시 그리지 않고 쓴 시각만 새로 한다.
    /// 가로가 없는 옛 썸네일은 큰 썸네일을 한 번 받아 둘 다 다시 그린다. 받거나 그리지 못했거나 한 쌍이 상한을 넘으면
    /// 있던 정사각형만으로 두고 다음 새로 고침에 다시 해 본다. 중간 위젯은 그동안 정사각형을 늘려 그린다.
    /// 쓸 정사각형이 없거나 그것도 상한을 넘으면 nil이다.
    private func thumbnail(of photo: Photo, usedBytes: inout Int) async -> String? {
        let name = Self.thumbnailName(of: photo)
        let urls = [store.thumbnailURL(name), store.thumbnailURL(WidgetStore.wideName(of: name))]
        let sizes = { urls.map { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } }
        /// 이미 있는 파일을 쓴다. 상한 안이면 쓴 시각을 새로 해 오래 안 쓴 것부터 지울 때 남게 한다.
        func reuse(_ sizes: [Int?]) -> String? {
            let size = sizes.compactMap(\.self).reduce(0, +)
            guard usedBytes + size <= byteLimit else { return nil }
            for (url, size) in zip(urls, sizes) where size != nil {
                try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: url.path(percentEncoded: false))
            }
            usedBytes += size
            return name
        }

        let existing = sizes()
        if existing[0] != nil, existing[1] != nil || !fetchesNewThumbnails { return reuse(existing) }
        // 1600px 썸네일을 줄인다. 512px는 3:2 사진의 짧은 변이 341px이라 정사각형으로 자르면 흐려진다.
        // 편집한 사진은 편집을 입힌 뒤 자른다(docs/PHOTO_EDIT.md 2절 "위젯").
        if fetchesNewThumbnails,
           let image = try? await repository.editedThumbnail(for: photo.id, editJson: photo.editJson, size: .large),
           let (square, wide) = Self.jpegs(image),
           usedBytes + square.count + wide.count <= byteLimit,
           (try? wide.write(to: urls[1], options: .atomic)) != nil,
           (try? square.write(to: urls[0], options: .atomic)) != nil {
            usedBytes += square.count + wide.count
            return name
        }
        // 서버에 닿지 않거나 5xx여도 업데이트 전의 정사각형으로 위젯이 비지 않게 한다. 가로만 새로 쓰였으면 그것도 센다.
        let now = sizes()
        return now[0] == nil ? nil : reuse(now)
    }

    /// 얼굴을 한 번 찾아 정사각형과 가로 썸네일을 같은 자리에 맞춰 자른다.
    static func jpegs(_ image: UIImage) -> (square: Data, wide: Data)? {
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        guard size.width > 0, size.height > 0 else { return nil }
        let focus = WidgetCrop.focus(in: image)
        let side = CGFloat(thumbnailSide)
        guard let square = WidgetCrop.jpeg(
            image, crop: WidgetCrop.rect(in: size, aspect: 1, focus: focus), output: CGSize(width: side, height: side)
        ),
            let wide = WidgetCrop.jpeg(
                image, crop: WidgetCrop.rect(in: size, aspect: wideSize.width / wideSize.height, focus: focus), output: wideSize
            )
        else { return nil }
        return (square, wide)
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

import Foundation

/// "새 사진으로 저장"의 사본을 올린다(docs/PHOTO_EDIT.md 5절). 사진 앱의 사진과 같은 저장 파일, 같은 `run`, 같은 `upload`를 쓴다.
/// 바탕 사진은 읽지도 바꾸지도 않는다. 서버에 쓰는 것은 새 사진의 기록과, 이 저장으로 만든 사진일 때의 태그뿐이다.
extension UploadQueue {
    enum CopyError: Error, Equatable {
        /// 같은 id의 사본이 이미 있다. 같은 저장을 두 번 넣지 않는다.
        case duplicate
    }

    /// 그린 파일이 든 `folder`를 큐 폴더로 옮기고 사본을 저장 파일에 남긴다. 남긴 뒤에는 올라갈 때까지 파일을 지우지 않는다.
    /// 옮긴 뒤 남기기 전에 앱이 꺼지면, 다음에 열 때 어느 것도 가리키지 않는 폴더로 보고 지운다. 그때는 아무것도 생기지 않는다.
    func addCopy(_ copy: EditCopy, from folder: URL) throws {
        guard let items = loadedItems else { throw QueueError.notOpened }
        guard !copies.contains(where: { $0.id == copy.id }) else { throw CopyError.duplicate }
        let target = filesURL.appending(path: copy.folder, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: folder, to: target)
        do {
            try save(items, copies: copies + [copy])
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }

    /// 실패한 사본을 다시 올릴 차례로 돌린다. 파일은 그대로 두었다.
    @discardableResult
    func retryCopy(_ id: EditCopy.ID) throws -> Bool {
        guard case .failed = copies.first(where: { $0.id == id })?.state else { return false }
        try updateCopy(id) { $0.state = .prepared }
        return true
    }

    /// 결과를 알린 사본을 치운다. 끝나지 않은 사본은 치우지 않는다. 그린 파일을 잃으면 다시 편집해야 한다.
    @discardableResult
    func removeCopy(_ id: EditCopy.ID) throws -> Bool {
        guard let items = loadedItems else { throw QueueError.notOpened }
        guard let copy = copies.first(where: { $0.id == id }), copy.isFinished else { return false }
        try save(items, copies: copies.filter { $0.id != id })
        try? FileManager.default.removeItem(at: filesURL.appending(path: copy.folder, directoryHint: .isDirectory))
        return true
    }

    /// 사본 하나를 끝까지, 또는 멈출 곳까지 진행한다.
    func send(_ copy: EditCopy, isInBackground: @Sendable () async -> Bool) async throws -> Outcome {
        switch copy.state {
        case .prepared:
            return try await record(copy, isInBackground: isInBackground)
        case let .recorded(photoId):
            return try await moveTags(of: copy, to: photoId, isInBackground: isInBackground)
        case .saved, .existing, .failed, .filesLost:
            return .done
        }
    }

    /// 받은 사진의 `edit_save_id`가 이 저장의 것일 때만 이 저장으로 만든 사진으로 본다. 201이든, 답을 잃고 다시 보내 200을 받았든 같다.
    /// 상태 코드로 가르면 다시 보낸 요청이 자기가 만든 사진을 200으로 받아 태그가 조용히 빠진다.
    private func record(_ copy: EditCopy, isInBackground: @Sendable () async -> Bool) async throws -> Outcome {
        let folder = filesURL.appending(path: copy.folder, directoryHint: .isDirectory)
        let file = { (name: String) in folder.appending(path: name) }
        let files = [copy.original, copy.thumbSmall, copy.thumbLarge].map(file)
        guard files.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
            try updateCopy(copy.id) { $0.state = .filesLost }
            return .done
        }
        let recorded: RecordedPhoto
        do {
            recorded = try await upload(
                copy.photo, original: file(copy.original), thumbSmall: file(copy.thumbSmall),
                thumbLarge: file(copy.thumbLarge), liveVideo: nil
            ).photo
        } catch is CancellationError {
            throw CancellationError()
        } catch APIError.server(status: 401, _) {
            throw QueueError.signedOut
        } catch {
            let failure = Self.failure(error)
            if failure == .unreachable, await isInBackground() { return .deferred }
            try updateCopy(copy.id) { $0.state = .failed(failure) }
            return .done
        }
        if recorded.editSaveId == copy.id {
            try updateCopy(copy.id) { $0.state = .recorded(photoId: recorded.id) }
        } else {
            // 같은 편집을 두 번 저장해 인코더가 같은 바이트를 냈거나, 다른 기기가 같은 파일을 먼저 올렸다. 그 사진에는 아무것도 쓰지 않는다.
            try updateCopy(copy.id) { $0.state = .existing(photoId: recorded.id, inTrash: recorded.deletedAt != nil) }
        }
        try? FileManager.default.removeItem(at: folder)
        guard let current = copies.first(where: { $0.id == copy.id }), case let .recorded(photoId) = current.state else { return .done }
        return try await moveTags(of: current, to: photoId, isInBackground: isInBackground)
    }

    /// 남은 태그 묶음을 차례로 붙인다. 하나 붙일 때마다 저장해 두어, 멈춘 뒤에는 남은 묶음부터 같은 변경 id로 보낸다.
    private func moveTags(of copy: EditCopy, to photoId: Photo.ID, isInBackground: @Sendable () async -> Bool) async throws -> Outcome {
        while let batch = copies.first(where: { $0.id == copy.id })?.tagBatches.first {
            try Task.checkCancellation()
            do {
                try await server.addTags(batch.tagIds, to: photoId, changeId: batch.changeId)
                try updateCopy(copy.id) { $0.tagBatches.removeFirst() }
            } catch is CancellationError {
                throw CancellationError()
            } catch APIError.server(status: 401, _) {
                throw QueueError.signedOut
            } catch PhotoRepositoryError.tagNotFound(let missing) {
                // 그사이 지운 태그만 빼고 나머지를 보낸다. 본문이 바뀌니 새 변경 id다. 같은 id로 다른 본문을 보내면 서버가 거절한다.
                try updateCopy(copy.id) { copy in
                    let left = batch.tagIds.filter { !missing.contains($0) }
                    copy.tagsDropped = true
                    if left.isEmpty || left == batch.tagIds {
                        copy.tagBatches.removeFirst()
                    } else {
                        copy.tagBatches[0] = EditCopy.TagBatch(tagIds: left, changeId: PhotoChange.newId())
                    }
                }
            } catch {
                // 답을 못 받았거나 서버가 잠깐 아프면(5xx, 429) 남겨 두고 다음 run에 같은 변경 id로 이어 한다. 앞에 있어도 미룬다.
                // 실패로 남기면 사진은 이미 기록됐는데 "다시 시도"가 뜨고, 빼고 끝내면 남은 태그를 잃고 "없어진 태그"로 잘못 알린다.
                // 미룬 사본은 이번 run에서 다시 잡지 않으니 쉬지 않고 다시 보내지 않는다.
                if Self.isTransient(error) { return .deferred }
                // 새 사진이 그사이 휴지통 비우기에 들어갔거나 서버가 거절했다(4xx). 사진은 기록됐으니 태그만 빼고 끝낸다.
                try updateCopy(copy.id) { $0.tagBatches = []; $0.tagsDropped = true }
            }
        }
        try updateCopy(copy.id) { $0.state = .saved(photoId: photoId) }
        return .done
    }

    /// 다시 보내면 될 수 있는 실패. 답이 없었거나, 서버가 잠깐 못 받았다(5xx, 429). 4xx 거절은 다시 보내도 같다.
    static func isTransient(_ error: any Error) -> Bool {
        switch error {
        case APIError.unreachable: true
        case let APIError.server(status, _), let APIError.invalidResponse(status): status == 429 || (500...599).contains(status)
        default: false
        }
    }

    private func updateCopy(_ id: EditCopy.ID, _ change: (inout EditCopy) -> Void) throws {
        guard let items = loadedItems else { throw QueueError.notOpened }
        var copies = copies
        guard let index = copies.firstIndex(where: { $0.id == id }) else { return }
        change(&copies[index])
        try save(items, copies: copies)
    }
}

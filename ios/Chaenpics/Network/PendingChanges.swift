import Foundation

/// 답을 받기 전의 변경 하나. 보내기 전에 디스크에 남기고, 서버가 답하면 지운다.
/// 답을 못 받았으면 같은 `change_id`와 같은 본문 바이트로 다시 보낸다(api/README "응답을 못 받았을 때").
struct PendingChange: Codable, Equatable, Sendable {
    let changeId: PhotoChange.ID
    let method: APIClient.Method
    let path: String
    /// 처음 만든 JSON 그대로. 다시 만들면 사진 순서나 값의 표기가 달라질 수 있다.
    let body: Data
    /// 이 변경이 바꾸는 사진. 같은 사진의 다음 변경은 이것의 답을 받은 뒤에 보낸다.
    let photoIds: Set<Photo.ID>
    /// 같은 사진의 변경이 여럿 남았으면 먼저 남긴 것부터 보낸다.
    let savedAt: Date
}

/// 남겨 둔 변경 파일을 읽지 못했다. 어느 사진의 변경인지 모르므로 파일을 그대로 두고 어떤 변경도 보내지 않는다.
/// 이 파일을 건너뛰고 보내면, 저장됐는지 모르는 그 변경이 나중에 도착해 이번 변경을 덮을 수 있다.
struct PendingChangesUnreadable: Error, Equatable {
    let fileName: String
}

/// 답을 기다리는 변경을 앱을 다시 켜도 남게 파일 하나씩 둔다.
struct PendingChangeStore: Sendable {
    let directory: URL

    static let standard = PendingChangeStore(
        directory: URL.applicationSupportDirectory.appending(path: "PendingChanges", directoryHint: .isDirectory)
    )

    /// 파일 이름이 되는 id라 서버처럼 UUID만 받는다. 다른 모양이면 서버도 400 `invalid_body`로 거절한다.
    static func isValid(_ changeId: PhotoChange.ID) -> Bool {
        UUID(uuidString: changeId) != nil
    }

    /// 다 쓴 뒤에 이름을 바꿔 넣어서, 중간에 앱이 꺼져도 반쯤 쓴 파일이 남지 않는다.
    func save(_ change: PendingChange) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(change).write(to: url(of: change.changeId), options: .atomic)
    }

    func remove(_ changeId: PhotoChange.ID) throws {
        do {
            try FileManager.default.removeItem(at: url(of: changeId))
        } catch CocoaError.fileNoSuchFile {}
    }

    /// 남긴 순서대로. 하나라도 읽지 못하면 `PendingChangesUnreadable`을 던진다.
    func all() throws -> [PendingChange] {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        return try files.filter { $0.pathExtension == "json" }.map { file in
            let name = file.lastPathComponent
            guard
                let data = try? Data(contentsOf: file),
                let change = try? JSONDecoder().decode(PendingChange.self, from: data),
                url(of: change.changeId).lastPathComponent == name
            else { throw PendingChangesUnreadable(fileName: name) }
            return change
        }
        .sorted { ($0.savedAt, $0.changeId) < ($1.savedAt, $1.changeId) }
    }

    private func url(of changeId: PhotoChange.ID) -> URL {
        directory.appending(path: "\(changeId.lowercased()).json")
    }
}

/// 이 앱의 쓰기를 하나씩 보낸다. 앞의 답을 받은 뒤에 다음을 보내서 같은 사진의 순서가 지켜지고,
/// 어느 사진을 바꾸는지 모르는 되돌리기도 앞의 변경과 엇갈리지 않는다. 한 사람이 손으로 누르는 쓰기라 줄이 길어지지 않는다.
actor ChangeSender {
    private let client: APIClient
    private let store: PendingChangeStore
    private let library: HTTPLibrarySync
    /// 답을 못 받았을 때 다시 보내기 전에 쉬는 시간. 다 쓰면 파일을 남긴 채 화면에 실패를 알린다.
    private let retryDelays: [Duration]
    private var last: Task<Void, Never>?

    init(client: APIClient, store: PendingChangeStore, library: HTTPLibrarySync, retryDelays: [Duration]) {
        self.client = client
        self.store = store
        self.library = library
        self.retryDelays = retryDelays
    }

    /// `change_id`를 받는 변경. 디스크에 남긴 뒤 보내고, 답을 못 받으면 같은 바이트로 다시 보낸다.
    /// 409 `change_id_reused`면 전체를 다시 받아 무엇이 저장됐는지 맞춘 뒤 새 id로 한 번 더 보낸다.
    /// 그래서 돌려주는 답의 `change_id`가 보낸 id와 다를 수 있다.
    func send<Response: Decodable & Sendable>(
        _ method: APIClient.Method, _ path: String, changeId: PhotoChange.ID, photoIds: Set<Photo.ID>,
        as _: Response.Type, body: @escaping @Sendable (PhotoChange.ID) throws -> Data
    ) async throws -> Response {
        guard PendingChangeStore.isValid(changeId) else { throw PhotoRepositoryError.invalidRequest }
        return try await inOrder { [library] in
            do {
                return try await self.save(method, path, changeId: changeId.lowercased(), photoIds: photoIds, body: body)
            } catch PhotoRepositoryError.changeIdReused {
                // 같은 id로 다른 내용이 먼저 저장됐다. 화면이 그 값을 보게 다시 받은 뒤에 이번 내용을 새 id로 보낸다.
                try await library.refresh()
                return try await self.save(method, path, changeId: PhotoChange.newId(), photoIds: photoIds, body: body)
            }
        }
    }

    private func save<Response: Decodable & Sendable>(
        _ method: APIClient.Method, _ path: String, changeId: PhotoChange.ID, photoIds: Set<Photo.ID>,
        body: @Sendable (PhotoChange.ID) throws -> Data
    ) async throws -> Response {
        let change = PendingChange(
            changeId: changeId, method: method, path: path, body: try body(changeId), photoIds: photoIds, savedAt: .now
        )
        let (status, data) = try await library.whileWriting {
            // 같은 id가 남아 있으면 사진이 달라도 먼저 보낸다. 같은 이름의 파일이라 그냥 쓰면 답을 모르는 변경이 사라진다.
            try await self.flush(touching: photoIds, orId: changeId)
            try self.store.save(change)
            return try await self.deliver(change)
        }
        return try APIClient.decode(status: status, data: data)
    }

    /// `change_id`가 없는 쓰기(폴더 만들기, 되돌리기). 디스크에 남기지 않고 답을 못 받으면 그대로 다시 보낸다.
    /// `flushAll`이면 남은 변경을 모두 먼저 보낸다. 되돌리기는 어느 사진의 것인지 몰라서다.
    /// 돌려주는 `retried`는 답을 못 받아 다시 보낸 적이 있는지다. 그랬으면 앞의 시도가 저장됐을 수 있다.
    func sendRetrying(
        _ method: APIClient.Method, _ path: String, body: Data, flushAll: Bool
    ) async throws -> (status: Int, data: Data, retried: Bool) {
        try await inOrder { [library] in
            try await library.whileWriting {
                if flushAll { try await self.flush(touching: nil) }
                return try await self.retrying { try await self.client.exchange(method, path, body: body) }
            }
        }
    }

    /// 휴지통 비우기. 변경 id가 없어서 답을 못 받아도 다시 보내지 않는다. 받는 쪽이 휴지통을 다시 읽고 남은 사진만 다시 확인받는다.
    func sendOnce(
        _ method: APIClient.Method, _ path: String, body: Data, photoIds: Set<Photo.ID>
    ) async throws -> (status: Int, data: Data) {
        try await inOrder { [library] in
            try await library.whileWriting {
                try await self.flush(touching: photoIds)
                return try await self.client.exchange(method, path, body: body)
            }
        }
    }

    /// 화면이 기다리다 떠나도 보내던 것은 끝까지 보낸다. 중간에 끊으면 저장됐는지 모르는 변경이 하나 더 생긴다.
    private func inOrder<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let previous = last
        let task = Task {
            await previous?.value
            return try await work()
        }
        last = Task { _ = await task.result }
        return try await task.value
    }

    /// 같은 사진의 남은 변경을 먼저 보낸다. `photoIds`가 nil이면 모두. 하나라도 답을 못 받으면 던져서 이번 것을 보내지 않는다.
    /// 앞의 것이 서버에 닿지도 못했으면 나중에 다시 보낸 때가 처음이 되어 이번 변경을 덮는다.
    private func flush(touching photoIds: Set<Photo.ID>?, orId changeId: PhotoChange.ID? = nil) async throws {
        for change in try store.all()
        where change.changeId == changeId || (photoIds.map { !$0.isDisjoint(with: change.photoIds) } ?? true) {
            // 답의 내용은 쓰지 않는다. 쓴 뒤에는 전체를 다시 받으므로 화면이 서버의 값을 본다.
            _ = try await deliver(change)
        }
    }

    /// 서버가 답하면 4xx여도 파일을 지운다. 4xx는 바꾸지 않았다는 뜻이고 다시 보내도 같다.
    private func deliver(_ change: PendingChange) async throws -> (status: Int, data: Data) {
        let answer = try await retrying { try await self.client.exchange(change.method, change.path, body: change.body) }
        // 지우지 못해도 다음에 같은 id로 다시 보낼 뿐이고, 서버는 이미 끝난 요청이라 바꾸지 않는다.
        try? store.remove(change.changeId)
        return (answer.status, answer.data)
    }

    /// 서버에 닿지 못했거나 5xx면 쉬었다가 같은 요청을 다시 보낸다. 끝까지 모르면 마지막 오류를 던진다.
    private func retrying(
        _ exchange: @Sendable () async throws -> (status: Int, data: Data)
    ) async throws -> (status: Int, data: Data, retried: Bool) {
        var lastError: any Error = APIError.unreachable(.unknown)
        for attempt in 0...retryDelays.count {
            if attempt > 0 { try? await Task.sleep(for: retryDelays[attempt - 1]) }
            do {
                let (status, data) = try await exchange()
                guard status >= 500 else { return (status, data, attempt > 0) }
                lastError = ServerError.decode(status: status, data: data)
            } catch {
                // 닿지 못함, HTTP가 아닌 답, 끊김. 모두 서버가 저장했는지 모른다.
                lastError = error
            }
        }
        throw lastError
    }
}

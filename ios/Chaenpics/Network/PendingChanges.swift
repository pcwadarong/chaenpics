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
    /// 장소 이름 채우기가 보낸 변경. 사용자가 고른 것이 아니라 사용자의 다음 수정에 밀려나도 된다.
    /// 이 칸이 생기기 전의 파일은 nil로 읽혀 사용자 변경으로 본다. 모르면 막는 쪽이 사용자 수정을 잃지 않는다.
    var isPlaceFill: Bool?
    /// 메모나 링크를 더하는 변경을 남길 때 그 주인(사진이나 하루)에게 이미 있던 메모나 링크의 id.
    /// 서버가 새 id를 정해서, 답을 잃으면 이 목록에 없는 것이 생겼는지로 들어갔는지 본다(`isApplied(in:)`).
    /// 받아 둔 목록이 없었거나 이 표시가 생기기 전 빌드가 남긴 파일이면 nil이고, 짐작하지 않는다.
    var attachmentIdsBefore: [String]?
    /// 고치기 시트가 본 메모나 링크. 다시 보내기 전에 서버의 지금 값과 견준다(`ChangeSender.resend`).
    /// 답을 기다리다 앱이 꺼지면 남은 변경이 다음에 켤 때 다시 나간다. 그사이 다른 기기가 고쳤으면 옛 글로 덮는다.
    /// 이 칸이 생기기 전의 파일은 nil이고, 지금처럼 견주지 않고 보낸다.
    var unchangedFrom: AttachmentSeen?
    /// 다른 곳에서 먼저 고쳤거나 지워 보내지 않은 메모, 링크의 글. 사용자가 읽고 버리게 남긴다.
    /// 저절로 나가지 않으므로 같은 사진의 다른 변경을 막지 않는다(`settle`). 다시 보내도 서버의 지금 값과 다시 견준다.
    var heldBack: Bool?
    /// 위치가 없는 사진에만 고른 장소를 넣는 변경(고른 사진 장소 넣기). 다시 보낼 때 그 사진이 아직 모두 위치가 없어야 보낸다.
    /// 그사이 다른 곳에서 위치를 넣었으면 같은 바이트로 덮게 된다. 이 칸이 생기기 전의 파일은 nil이고 견주지 않는다.
    var fillsEmptyLocation: Bool?
}

/// 고치기에서 본 메모나 링크. 서버의 지금 목록에 그 id가 같은 값으로 있는지 본다.
/// 없으면 견주지 않는다. 서버가 없다고 답하게 둔다(`memo_not_found`).
enum AttachmentSeen: Codable, Equatable, Sendable {
    case memo(Memo)
    case link(PhotoLink)

    func isCurrent(in library: HTTPLibrary) -> Bool {
        switch self {
        case .memo(let seen): library.memos.first { $0.id == seen.id }.map { $0 == seen } ?? true
        case .link(let seen): library.links.first { $0.id == seen.id }.map { $0 == seen } ?? true
        }
    }
}

/// 지금 보내는 쓰기가 장소 이름 채우기인지. 채우기가 `editPhotos`를 이 안에서 부르면 `ChangeSender`가 대기 파일에 표시한다.
/// 저장소 프로토콜에 인자를 더하지 않으려고 task-local로 둔다.
enum PlaceFillWrite {
    @TaskLocal static var isOn = false
}

/// 지금 보내는 쓰기가 위치 없는 사진에만 장소를 넣는 것인지(`PendingChange.fillsEmptyLocation`). `PlaceFillWrite`와 같은 까닭으로 task-local이다.
enum EmptyLocationWrite {
    @TaskLocal static var isOn = false
}

/// 남겨 둔 변경 파일을 읽지 못했다. 어느 사진의 변경인지 모르므로 파일을 그대로 두고 어떤 변경도 보내지 않는다.
/// 이 파일을 건너뛰고 보내면, 저장됐는지 모르는 그 변경이 나중에 도착해 이번 변경을 덮을 수 있다.
struct PendingChangesUnreadable: Error, Equatable {
    let fileName: String
}

/// 남은 변경이 어느 서버로 갈 것인지 확인하지 못했다(적어 둔 주소나 폴더를 읽지 못했거나, 주소를 적지 못했다).
/// 파일 하나의 문제가 아니라 치울 것이 없다. 다시 확인될 때까지 어떤 변경도 보내지 않는다.
struct PendingChangesServerUnconfirmed: Error, Equatable {}

/// 적어 둔 서버 주소 파일은 읽었는데 글자가 깨졌다(UTF-8이 아님). 다시 읽어도 같아서 사용자가 치워야 풀린다
/// (`PendingChangeStore.setAsideBrokenServer`). `pendingCount`는 치울 때 함께 옆에 둘 남은 변경 수다.
struct PendingChangesServerMarkerBroken: Error, Equatable {
    let pendingCount: Int
}

/// 답을 기다리는 변경을 앱을 다시 켜도 남게 파일 하나씩 둔다.
struct PendingChangeStore: Sendable {
    let directory: URL
    /// 남긴 변경을 보낼 서버(`claim`). nil이면 확인하지 않는다. 시험이 저장소를 만들기 전에 파일을 넣을 때 쓴다.
    var server: URL?

    init(directory: URL, server: URL? = nil) {
        self.directory = directory
        self.server = server
    }

    /// 이 서버로 보낼 변경만 읽는 같은 저장소.
    func serving(_ server: URL) -> PendingChangeStore { PendingChangeStore(directory: directory, server: server) }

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

    /// 읽지 못한 파일을 지우지 않고 이름만 바꿔 치운다. `all()`은 .json만 읽어서 더는 쓰기를 막지 않는다.
    /// 어느 사진의 무슨 변경인지 모르는 파일이라, 나중에 꺼내 볼 수 있게 남긴다.
    func setAside(fileName: String) throws {
        let file = directory.appending(path: fileName)
        guard file.pathExtension == "json", file.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL
        else { return }
        let target = directory.appending(path: "\(fileName).unreadable-\(UUID().uuidString.lowercased())")
        do {
            try FileManager.default.moveItem(at: file, to: target)
        } catch CocoaError.fileNoSuchFile {}
    }

    /// 남긴 변경을 이 서버로 보낸다. 적어 둔 주소가 다르면 남은 파일을 지우지 않고 이름만 바꿔 치운다(`all()`이 읽지 않는다).
    /// 다른 서버의 사진 id가 같아도 다른 사진이라, 그대로 보내면 엉뚱한 사진이 바뀐다. `all()`이 읽기 전에 부른다.
    /// 주소를 적어 둔 적이 없으면 이 주소를 적고 파일은 그대로 둔다. 이 표시가 생기기 전 빌드가 남긴 파일이다.
    /// 치우지 못한 파일이 있으면 `PendingChangesUnreadable`, 주소나 폴더를 읽거나 적지 못하면 `PendingChangesServerUnconfirmed`,
    /// 주소의 글자가 깨졌으면 `PendingChangesServerMarkerBroken`을 던져 어떤 변경도 보내지 않는다.
    /// 읽지 못한 것을 없는 것으로 보면 옛 파일을 둔 채 새 주소를 적는다.
    /// 그대로 두면 옛 서버의 파일을 새 서버로 다시 보내거나, 새 서버에 없는 사진이라 들어간 것으로 보고 지운다.
    private func claim() throws {
        guard let server else { return }
        let name = server.absoluteString
        let saved: String?
        do {
            let data = try Data(contentsOf: marker)
            // 읽기는 됐는데 글자가 깨졌으면 다시 읽어도 같다. 읽지 못한 것(권한, 잠긴 폰)과 달리 치울 길을 준다.
            guard let text = String(data: data, encoding: .utf8) else {
                throw PendingChangesServerMarkerBroken(pendingCount: (try? pendingFiles().count) ?? 0)
            }
            saved = text
        } catch CocoaError.fileReadNoSuchFile {
            saved = nil
        } catch let error as PendingChangesServerMarkerBroken {
            throw error
        } catch {
            throw PendingChangesServerUnconfirmed()
        }
        if saved == name { return }
        if saved != nil {
            try moveAside(suffix: "other-server")
        }
        try write(name)
    }

    /// 적어 둔 서버 주소의 글자가 깨졌을 때만 치운다. 어느 서버의 변경인지 모르므로 남은 변경도 보내지 않고
    /// 다른 서버의 것처럼 이름만 바꿔 옆에 둔다(지우지 않는다). 그다음 이 서버를 적어 다른 쓰기를 다시 연다.
    /// 남은 변경을 그대로 두고 주소만 새로 적으면, 옛 서버의 변경이 이 서버의 같은 id 사진으로 간다.
    /// 읽을 수 있는 주소면 아무것도 하지 않는다. 남은 변경이 보내지 못한 채 옆으로 가면 안 된다.
    func setAsideBrokenServer() throws {
        guard let server, let data = try? Data(contentsOf: marker), String(data: data, encoding: .utf8) == nil else { return }
        try moveAside(suffix: "unknown-server")
        let broken = marker.deletingLastPathComponent().appending(path: "\(marker.lastPathComponent).broken-\(UUID().uuidString.lowercased())")
        do {
            try FileManager.default.moveItem(at: marker, to: broken)
        } catch CocoaError.fileNoSuchFile {}
        try write(server.absoluteString)
    }

    private var marker: URL { directory.deletingLastPathComponent().appending(path: "\(directory.lastPathComponent).server") }

    private func pendingFiles() throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            throw PendingChangesServerUnconfirmed()
        }
    }

    /// 남은 변경 파일의 이름을 바꿔 `all()`이 읽지 않게 한다. 하나라도 못 옮기면 그 파일을 알리고 멈춘다.
    private func moveAside(suffix: String) throws {
        let aside = UUID().uuidString.lowercased()
        for file in try pendingFiles() {
            let target = directory.appending(path: "\(file.lastPathComponent).\(suffix)-\(aside)")
            do {
                try FileManager.default.moveItem(at: file, to: target)
            } catch {
                throw PendingChangesUnreadable(fileName: file.lastPathComponent)
            }
        }
    }

    private func write(_ name: String) throws {
        do {
            try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(name.utf8).write(to: marker, options: .atomic)
        } catch {
            // 적지 못하면 다음에 새 서버의 파일까지 옛 서버의 것으로 보고 치운다. 적을 때까지 보내지 않는다.
            throw PendingChangesServerUnconfirmed()
        }
    }

    /// 남긴 순서대로. 하나라도 읽지 못하거나 다른 서버의 파일을 치우지 못하면 `PendingChangesUnreadable`을 던진다.
    func all() throws -> [PendingChange] {
        try claim()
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

/// 보내기 전에 화면이 본 값이 서버보다 오래되지 않았는지 확인한다(`HTTPLibrarySync.confirmCurrent`). 막히면 디스크에 남기지 않는다.
///
/// 이 앱의 쓰기를 하나씩 보낸다. 앞의 답을 받은 뒤에 다음을 보내서 같은 사진의 순서가 지켜지고,
/// 어느 사진을 바꾸는지 모르는 되돌리기도 앞의 변경과 엇갈리지 않는다. 한 사람이 손으로 누르는 쓰기라 줄이 길어지지 않는다.
///
/// 답을 못 받아 화면에 실패로 알린 변경은 파일로 남는다. 그 변경을 사용자 확인 없이 나중에 보내지 않는다.
/// 별을 누르러 왔는데 며칠 전 실패한 휴지통 요청이 먼저 가면, 사용자가 모르는 사이에 사진이 휴지통으로 간다.
/// 같은 사진을 다시 바꿀 때(`settle`):
/// - 이번 변경이 남은 변경의 값을 모두 다시 고른 것이면 사용자의 새 선택이 이긴다. 남은 변경의 id로 이번 값을 보낸다.
///   같은 값을 다시 고른 재시도는 같은 바이트가 되고, 다른 값이면 앞의 값은 보내지 않는다.
///   앞의 요청이 늦게 서버에 닿아도 같은 id라 서버가 `change_id_reused`로 거절해서 이번 값을 덮지 못한다.
/// - 아니면 서버의 지금 값을 읽어, 이미 들어갔으면 파일만 지우고, 아니면 이번 변경도 보내지 않고 `pendingChangeNotSent`를 던진다.
///   다시 보내거나 버리는 것은 사용자가 고른다(`unsent`, `resend`, `discard`. 화면은 `PendingChangesSheet`).
actor ChangeSender {
    /// 쓰기 요청 하나를 기다리는 시간. 그동안 전체 받기가 기다리므로 세션 기본값(60초)보다 짧게 둔다.
    /// 휴지통 비우기는 서버가 R2에서 지우는 동안 답이 늦을 수 있어 기본값을 쓴다.
    static let writeTimeout: Duration = .seconds(15)
    /// 서버가 받지도 않고 거절한 답. 파일을 지우면 실패로 알린 변경이 기록 없이 사라지므로 남긴다.
    static let keptStatuses: Set<Int> = [401, 429]

    private let client: APIClient
    private let store: PendingChangeStore
    private let library: HTTPLibrarySync
    /// 답을 못 받았을 때 다시 보내기 전에 쉬는 시간. 다 쓰면 파일을 남긴 채 화면에 실패를 알린다.
    private let retryDelays: [Duration]
    private var last: Task<Void, Never>?
    /// 이번에 켠 뒤 보낸 변경이 바꾼 사진. 되돌리기 앞에서 그 사진의 남은 변경만 확인한다.
    /// 앱을 다시 켜면 되돌리기 목록도 비므로 디스크에 남기지 않는다.
    private var photoIdsOfSent: [PhotoChange.ID: Set<Photo.ID>] = [:]
    /// 파일로 남긴 뒤 답을 기다리는 변경. 보내지 못한 변경 목록(`unsent`)에서 뺀다. 아직 실패하지 않았다.
    private var delivering: PhotoChange.ID?
    /// 서버로 보낸 쓰기 수. 버린 변경을 되살릴 때 그사이 다른 쓰기가 들어갔을 수 있는지 본다(`keep`).
    private var sentCount = 0

    init(client: APIClient, store: PendingChangeStore, library: HTTPLibrarySync, retryDelays: [Duration]) {
        self.client = client
        self.store = store
        self.library = library
        self.retryDelays = retryDelays
    }

    /// `change_id`를 받는 변경. 디스크에 남긴 뒤 보내고, 답을 못 받으면 같은 바이트로 다시 보낸다.
    /// 409 `change_id_reused`면 전체를 다시 받아 무엇이 저장됐는지 맞춘 뒤 새 id로 한 번 더 보낸다.
    /// 그래서 답의 `change_id`가 보낸 id와 다를 수 있다. 받는 쪽은 보낸 id가 아니라 답의 id로 되돌린다.
    /// `patch`는 답에서 받아 둔 목록에 넣을 값이다. 줄 안에서 넣어야 앞 쓰기의 답이 뒤 쓰기의 답을 덮지 않는다.
    /// `unchangedFrom`은 처음 보내기 직전에 받아 둔 목록과 견준다(`HTTPLibrarySync.whileWriting`). 다르면 보내지 않고 남기지도 않는다.
    /// 남긴 파일에도 적어, 답을 못 받아 다시 보낼 때 서버의 지금 값과 다시 견준다(`resendNow`).
    func send<Response: Decodable & Sendable>(
        _ method: APIClient.Method, _ path: String, changeId: PhotoChange.ID, photoIds: Set<Photo.ID>,
        as _: Response.Type, unchangedFrom: AttachmentSeen? = nil,
        patch: @escaping @Sendable (Response) -> LibraryPatch,
        body: @escaping @Sendable (PhotoChange.ID) throws -> Data
    ) async throws -> Response {
        guard PendingChangeStore.isValid(changeId) else { throw PhotoRepositoryError.invalidRequest }
        let isPlaceFill = PlaceFillWrite.isOn
        let fillsEmptyLocation = EmptyLocationWrite.isOn
        return try await inOrder { [library] in
            try await library.confirmCurrent()
            let response: Response
            do {
                response = try await self.save(
                    method, path, changeId: changeId.lowercased(), photoIds: photoIds, isPlaceFill: isPlaceFill,
                    fillsEmptyLocation: fillsEmptyLocation, unchangedFrom: unchangedFrom, body: body
                )
            } catch PhotoRepositoryError.changeIdReused {
                // 같은 id로 다른 내용이 먼저 저장됐다. 화면이 그 값을 보게 다시 받은 뒤에 이번 내용을 새 id로 보낸다.
                try await library.refresh()
                response = try await self.save(
                    method, path, changeId: PhotoChange.newId(), photoIds: photoIds, isPlaceFill: isPlaceFill,
                    fillsEmptyLocation: fillsEmptyLocation, unchangedFrom: unchangedFrom, body: body
                )
            }
            await library.apply(patch(response))
            return response
        }
    }

    private func save<Response: Decodable & Sendable>(
        _ method: APIClient.Method, _ path: String, changeId: PhotoChange.ID, photoIds: Set<Photo.ID>, isPlaceFill: Bool,
        fillsEmptyLocation: Bool, unchangedFrom: AttachmentSeen?, body: @Sendable (PhotoChange.ID) throws -> Data
    ) async throws -> Response {
        func pending(_ id: PhotoChange.ID) throws -> PendingChange {
            PendingChange(
                changeId: id, method: method, path: path, body: try body(id), photoIds: photoIds, savedAt: .now,
                isPlaceFill: isPlaceFill ? true : nil, unchangedFrom: unchangedFrom,
                fillsEmptyLocation: fillsEmptyLocation ? true : nil
            )
        }
        var change = try pending(changeId)
        if let replaced = try await settle(touching: photoIds, before: change) { change = try pending(replaced) }
        change.attachmentIdsBefore = await library.lastReceived().flatMap(change.attachmentIds(in:))
        delivering = change.changeId
        defer { delivering = nil }
        try store.save(change)
        let status: Int, data: Data
        var unchanged: (@Sendable (HTTPLibrary) -> Bool)?
        if let unchangedFrom { unchanged = { unchangedFrom.isCurrent(in: $0) } }
        do {
            (status, data) = try await deliver(change, unchanged: unchanged)
        } catch let error as AttachmentChangedElsewhere {
            try? store.remove(change.changeId)
            throw error
        }
        if (200..<300).contains(status) { photoIdsOfSent[change.changeId] = photoIds }
        return try APIClient.decode(status: status, data: data)
    }

    /// `change_id`가 없는 쓰기(폴더 만들기, 되돌리기). 디스크에 남기지 않고 답을 못 받으면 그대로 다시 보낸다.
    /// `undoing`이면 되돌릴 변경의 사진에 남은 변경을 먼저 확인한다. 이번에 켠 뒤 보낸 변경이 아니라 사진을 모르면 모두 확인한다.
    /// 돌려주는 `retried`는 답을 못 받아 다시 보낸 적이 있는지다. 그랬으면 앞의 시도가 저장됐을 수 있다.
    func sendRetrying(
        _ method: APIClient.Method, _ path: String, body: Data, undoing: PhotoChange.ID?,
        patch: @escaping @Sendable (_ status: Int, _ data: Data) -> LibraryPatch
    ) async throws -> (status: Int, data: Data, retried: Bool) {
        // 되돌릴 변경은 답을 받은 것이라 앞에 줄 선 쓰기를 기다리지 않아도 사진을 안다.
        let settling: Set<Photo.ID>?? = undoing.map { photoIdsOfSent[$0.lowercased()] }
        return try await inOrder { [library, client] in
            try await library.confirmCurrent()
            if let settling { _ = try await self.settle(touching: settling, before: nil) }
            let answer = try await self.retrying {
                try await client.exchange(method, path, body: body, timeout: Self.writeTimeout)
            }
            await library.apply(patch(answer.status, answer.data))
            // 변경 id가 없어 앞의 시도가 저장됐는지 모른다. 답은 마지막 시도의 것뿐이다.
            if answer.retried { await library.needsFetch() }
            return answer
        }
    }

    /// 휴지통 비우기. 변경 id가 없어서 답을 못 받아도 다시 보내지 않는다. 받는 쪽이 휴지통을 다시 읽고 남은 사진만 다시 확인받는다.
    func sendOnce(
        _ method: APIClient.Method, _ path: String, body: Data, photoIds: Set<Photo.ID>,
        patch: @escaping @Sendable (_ status: Int, _ data: Data) -> LibraryPatch
    ) async throws -> (status: Int, data: Data) {
        try await inOrder { [library, client] in
            try await library.confirmCurrent()
            _ = try await self.settle(touching: photoIds, before: nil)
            let answer = try await self.counted {
                try await library.whileWriting { try await client.exchange(method, path, body: body) }
            }
            await library.apply(patch(answer.status, answer.data))
            return answer
        }
    }

    /// 화면이 기다리다 떠나도 보내던 것은 끝까지 보낸다. 중간에 끊으면 저장됐는지 모르는 변경이 하나 더 생긴다.
    private func inOrder<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let previous = last
        let task = Task {
            await previous?.value
            // 끝나면 남은 파일이 바뀌었을 수 있다. 실패해서 남았든, 보내서 지웠든 화면 아래 알림이 다시 본다.
            defer { ServerConnectionNotice.post() }
            return try await work()
        }
        last = Task { _ = await task.result }
        return try await task.value
    }

    /// 사용자에게 보일 보내지 못한 변경. 지금 보내는 중인 것은 아직 실패하지 않아 뺀다. 남긴 순서대로다.
    /// 읽지 못한 파일이 있으면 `PendingChangesUnreadable`을 던진다. 그 파일을 치우기 전에는 어떤 변경도 보내지 않는다.
    /// 장소 이름 채우기가 남긴 것은 사용자가 고른 변경이 아니라 보이지 않는다. 다음 채우기가 정리한다(`resendUnsentPlaceFills`).
    func unsent() throws -> [PendingChange] {
        try store.all().filter { $0.changeId != delivering && !$0.yieldsToUser }
    }

    /// 답을 받지 못한 변경 전부. 지금 보내는 중이거나 다시 보내려고 쉬는 중인 것도 넣는다.
    /// 사진 앱 지우기처럼 곧 서버에 들어갈 수 있는 변경을 모두 봐야 하는 곳이 쓴다.
    func unanswered() throws -> [PendingChange] {
        try store.all()
    }

    /// 보내지 못한 변경 가운데 서버의 지금 값이 이미 그 변경을 한 뒤인 것의 파일을 지운다. 목록을 보여주기 전에 부른다.
    func dropApplied() async throws {
        try await inOrder { try await self.dropAppliedNow() }
    }

    private func dropAppliedNow() async throws {
        let pending = try store.all()
        guard !pending.isEmpty else { return }
        let current = try await library.reload()
        for change in pending {
            if change.isApplied(in: current) {
                try? store.remove(change.changeId)
            } else if change.heldBack != true, change.lostTarget(in: current) {
                try? store.save(change.held())
            }
        }
    }

    /// 사용자가 고른 보내지 못한 변경 하나를 같은 id와 같은 바이트로 다시 보낸다. 이미 들어갔으면 서버가 다시 바꾸지 않는다.
    /// 화면이 지금 본 값으로 고른 쓰기가 아니라 앞서 고른 것을 다시 보내는 것이라 `confirmCurrent`를 거치지 않는다.
    /// 같은 사진에 그보다 먼저 남은 변경이 있으면 보내지 않고 `pendingChangeNotSent`를 던진다. 순서를 바꾸면 앞의 것이 나중 것을 덮는다.
    /// 서버가 4xx로 거절하면 파일을 지우고 그 오류를 던진다. 답을 못 받으면 파일을 남기고 던진다.
    /// 메모, 링크를 그사이 다른 곳에서 고쳤으면 `AttachmentChangedElsewhere`, 지웠으면 `AttachmentRemovedElsewhere`를 던진다.
    /// 둘 다 보내지 않고 파일은 `heldBack`으로 남긴다.
    /// `change_id_reused`만은 거절이 아니라 앞의 값이 그 id로 들어간 것이라 새 id로 다시 보낸다.
    func resend(_ changeId: PhotoChange.ID) async throws {
        try await inOrder { try await self.resendNow(changeId) }
    }

    private func resendNow(_ changeId: PhotoChange.ID) async throws {
        let all = try store.all()
        guard let index = all.firstIndex(where: { $0.changeId == changeId }) else { return }
        var change = all[index]
        // 채우기가 남긴 것은 사용자의 변경에 밀려나므로 앞에 있어도 기다리지 않는다. 다시 보낼 때 빈 칸만 채워 이번 값을 덮지 않는다.
        let earlier = all[..<index].filter { !$0.yieldsToUser && $0.heldBack != true }.flatMap { $0.photoIds.intersection(change.photoIds) }
        if !earlier.isEmpty { throw PhotoRepositoryError.pendingChangeNotSent(Set(earlier).sorted()) }
        if change.unchangedFrom != nil || change.writtenText != nil, change.method == .patch {
            // 앞서 보낸 것이 들어갔으면 보낼 것이 없다. 아니면 고칠 때 본 값이 아직 서버의 값인지 본다.
            // 받아 둔 목록이 아니라 서버의 지금 값으로 본다. 켠 직후면 받아 둔 것은 디스크의 옛 값일 수 있다.
            let current = try await library.reload()
            if change.isApplied(in: current) {
                try store.remove(change.changeId)
                return
            }
            // 다른 곳에서 먼저 고치거나 지웠으면 보내지 않는다. 파일은 남겨 폰에서 쓴 글을 목록에서 읽고 복사할 수 있게 한다.
            // 지우는 것은 사용자의 버리기뿐이다. 지운 메모로 보내면 서버가 404로 거절해 파일이 지워진다.
            if change.lostTarget(in: current) {
                try store.save(change.held())
                throw AttachmentRemovedElsewhere()
            }
            if let seen = change.unchangedFrom, !seen.isCurrent(in: current) {
                try store.save(change.held())
                throw AttachmentChangedElsewhere()
            }
        }
        if change.fillsEmptyLocationByShape {
            // 장소 이름 채우기(`resendPlaceFills`)처럼 사진이 아직 모두 위치가 없을 때만 보낸다. 같은 id라 본문을 줄여 보낼 수 없다.
            let current = try await library.reload()
            let photos = Dictionary((current.photos + current.trashed.map(\.photo)).map { ($0.id, $0) }) { first, _ in first }
            if change.isApplied(to: photos) {
                try store.remove(change.changeId)
                return
            }
            // 위치가 생긴 사진이 먼저다. 없어진 사진만 있으면 다른 일이라 글을 가른다.
            if change.photoIds.contains(where: { photos[$0]?.location != nil }) {
                try store.save(change.held())
                throw LocationAddedElsewhere()
            }
            if change.photoIds.contains(where: { photos[$0] == nil }) {
                try store.save(change.held())
                throw PhotoGoneElsewhere()
            }
        }
        // 견주기를 다시 지나 보낸다. 답을 못 받으면 들어갔는지 모르는 변경이라 다시 순서를 지킨다.
        if change.heldBack == true {
            change.heldBack = nil
            try store.save(change)
        }
        delivering = change.changeId
        defer { delivering = nil }
        var (status, data) = try await deliver(change, keepingReused: true)
        var sent = change
        if case PhotoRepositoryError.changeIdReused? = Self.failure(status: status, data: data) {
            // 같은 사진을 다시 고른 값이 앞의 id로 남았는데(`settle`), 앞의 값이 답 없이 그 id로 저장됐다.
            // 이 파일이 사용자의 마지막 선택이라 지우지 않고 `send`처럼 목록을 다시 받은 뒤 새 id로 한 번 더 보낸다.
            // 새 파일을 남긴 뒤에 옛 파일을 지운다. 그 사이에 앱이 꺼져도 마지막 선택이 남는다.
            sent = try change.renamed(PhotoChange.newId())
            delivering = sent.changeId
            try store.save(sent)
            try store.remove(change.changeId)
            try await library.refresh()
            (status, data) = try await deliver(sent)
        }
        if let error = Self.failure(status: status, data: data) { throw error }
        photoIdsOfSent[sent.changeId] = sent.photoIds
    }

    private static func failure(status: Int, data: Data) -> (any Error)? {
        (200..<300).contains(status) ? nil : ServerError.decode(status: status, data: data)
    }

    /// 보내지 못한 변경을 보내지 않기로 하고 파일을 지운다. 서버에 이미 들어갔으면 그 값은 그대로 남는다.
    /// 돌려준 것으로 `keep`을 부르면 되살린다. 없는 id면 nil이다.
    func discard(_ changeId: PhotoChange.ID) async throws -> DiscardedChange? {
        try await inOrder { try await self.discardNow(changeId) }
    }

    private func discardNow(_ changeId: PhotoChange.ID) throws -> DiscardedChange? {
        guard let change = try store.all().first(where: { $0.changeId == changeId }) else { return nil }
        try store.remove(change.changeId)
        return DiscardedChange(change: change, sentCount: sentCount)
    }

    /// 버린 변경을 되살린다. 그사이 서버가 다른 변경을 받았으면 되살리지 않고 `discardedChangeOutdated`를 던진다.
    /// 되살린 옛 변경을 나중에 다시 보내면 그 뒤에 보낸 변경을 덮을 수 있다.
    func keep(_ discarded: DiscardedChange) async throws {
        try await inOrder { try await self.keepNow(discarded) }
    }

    private func keepNow(_ discarded: DiscardedChange) throws {
        guard discarded.sentCount == sentCount else { throw DiscardedChangeOutdated() }
        try store.save(discarded.change)
    }

    /// 읽지 못한 변경 파일을 치워 다른 쓰기를 다시 연다. 파일은 지우지 않는다(`PendingChangeStore.setAside`).
    func setAsideUnreadable(fileName: String) async throws {
        try await inOrder { try await self.setAsideNow(fileName) }
    }

    /// 글자가 깨진 서버 주소를 치운다. 남은 변경은 보내지 않고 함께 옆에 둔다(`PendingChangeStore.setAsideBrokenServer`).
    func setAsideBrokenServerMarker() async throws {
        try await inOrder { [store] in try store.setAsideBrokenServer() }
    }

    private func setAsideNow(_ fileName: String) throws { try store.setAside(fileName: fileName) }

    /// 같은 사진(`photoIds`가 nil이면 모든 사진)에 남은 변경을 이번 변경 앞에서 정리한다. 남은 변경의 옛 값은 보내지 않는다.
    /// 돌려주는 id가 있으면 이번 값을 그 남은 변경의 id로 보낸다(타입 설명). 그 파일은 이번 값으로 덮인다.
    /// 다시 덮이지 않는 남은 변경은 서버의 지금 값이 그 변경을 한 뒤의 값이면 파일만 지우고, 아니면 남기고 던진다.
    /// 앞의 것을 건너뛰고 이번 것만 보내면, 나중에 사용자가 앞의 것을 다시 보낼 때 이번 변경을 덮는다.
    /// `change`와 id도 본문도 같은 파일은 사용자가 같은 변경을 다시 시도한 것이라 그대로 다시 보낸다.
    private func settle(touching photoIds: Set<Photo.ID>?, before change: PendingChange?) async throws -> PhotoChange.ID? {
        let pending = try store.all().filter { earlier in
            if let change, earlier.changeId == change.changeId { return earlier.body != change.body }
            return photoIds.map { !$0.isDisjoint(with: earlier.photoIds) } ?? true
        }
        var replaced = change.flatMap { change in pending.first { $0.isCovered(by: change) } }
        let rest = pending.filter { $0.changeId != replaced?.changeId }
        guard !rest.isEmpty else { return replaced?.changeId }
        // 목록이 계속 바뀌어 새로 받지 못하면 던진다. 남은 파일은 그대로다.
        let current = try await library.reload()
        var blocked: Set<Photo.ID> = []
        for earlier in rest {
            guard earlier.isApplied(in: current) else {
                // 장소 이름 채우기가 남긴 것은 사용자가 고른 변경이 아니라 밀려나도 된다. 다음 채우기가 다시 찾는다.
                if earlier.yieldsToUser {
                    try? store.remove(earlier.changeId)
                } else if earlier.heldBack == true {
                    // 견줘서 보내지 않기로 한 글이라 저절로 나가지 않는다. 이번 쓰기가 덮을 일이 없어 막지 않는다.
                } else {
                    blocked.formUnion(earlier.photoIds)
                }
                continue
            }
            // 값으로는 들어갔어도 요청이 시간 제한 뒤에 늦게 닿을 수 있다. 그 id로 이번 값을 보내면 늦게 닿은 요청이 거절된다.
            // 정말 들어갔으면 서버가 `change_id_reused`로 답하고 새 id로 다시 보낸다(`send`).
            if replaced == nil, let change, earlier.method == change.method, earlier.path == change.path {
                replaced = earlier
            } else {
                try? store.remove(earlier.changeId)
            }
        }
        if !blocked.isEmpty { throw PhotoRepositoryError.pendingChangeNotSent(blocked.sorted()) }
        return replaced?.changeId
    }

    /// 장소 이름 채우기가 답을 못 받고 남긴 변경을 정리한다. 서버의 그 칸이 아직 비어 있으면 같은 id와 바이트로 다시 보내고,
    /// 이미 채워졌거나 사진이 없으면 파일만 지운다. 사람이 고른 이름을 덮지 않는다. 보내지 못하면 파일을 남기고 던진다.
    func resendUnsentPlaceFills() async throws {
        try await inOrder { try await self.resendPlaceFills() }
    }

    private func resendPlaceFills() async throws {
        let fills = try store.all().filter(\.yieldsToUser)
        guard !fills.isEmpty else { return }
        let current = try await library.reload()
        let photos = Dictionary((current.photos + current.trashed.map(\.photo)).map { ($0.id, $0) }) { first, _ in first }
        for fill in fills {
            guard !fill.isApplied(to: photos), fill.fillsOnlyEmpty(in: photos) else {
                try? store.remove(fill.changeId)
                continue
            }
            _ = try await deliver(fill)
        }
    }

    /// 서버가 답하면 4xx여도 파일을 지운다. 4xx는 바꾸지 않았다는 뜻이고 다시 보내도 같다.
    /// 401, 429는 서버가 내용을 보지도 않은 것이라 남기고 던진다.
    /// `keepingReused`면 `change_id_reused`일 때 파일을 남긴다. 받는 쪽이 새 id의 파일을 남긴 뒤 지운다(`resendNow`).
    private func deliver(
        _ change: PendingChange, keepingReused: Bool = false, unchanged: (@Sendable (HTTPLibrary) -> Bool)? = nil
    ) async throws -> (status: Int, data: Data) {
        let answer = try await retrying(unchanged: unchanged) { [client] in
            try await client.exchange(change.method, change.path, body: change.body, timeout: Self.writeTimeout)
        }
        if Self.keptStatuses.contains(answer.status) { throw ServerError.decode(status: answer.status, data: answer.data) }
        if keepingReused, case PhotoRepositoryError.changeIdReused? = Self.failure(status: answer.status, data: answer.data) {
            return (answer.status, answer.data)
        }
        // 지우지 못해도 다음에 확인할 때 이미 들어간 것으로 보여 지워진다.
        try? store.remove(change.changeId)
        return (answer.status, answer.data)
    }

    /// 서버로 보낸 쓰기를 센다(`keep`). 변경 id가 있든 없든(되돌리기, 폴더 만들기, 휴지통 비우기) 서버의 값을 바꿨을 수 있다.
    /// 보내기 전에 센다. 서버에 닿았는데 답만 잃은 쓰기도 저장됐을 수 있어, 그 뒤에 옛 변경을 되살리면 덮는다.
    private func counted(
        _ exchange: () async throws -> (status: Int, data: Data)
    ) async rethrows -> (status: Int, data: Data) {
        sentCount += 1
        return try await exchange()
    }

    /// 서버에 닿지 못했거나 5xx면 쉬었다가 같은 요청을 다시 보낸다. 끝까지 모르면 마지막 오류를 던진다.
    /// 전체 받기와 겹치지 않게 막는 것은 요청 하나를 보내는 동안뿐이다. 쉬는 동안에는 화면이 목록을 받을 수 있다.
    /// 4xx와 5xx 뒤에는 다음 읽기가 목록을 다시 받는다. 거절은 받아 둔 값이 서버와 달라서일 때가 많고, 5xx는 저장됐는지 모른다.
    /// `unchanged`는 첫 시도에만 본다. 다시 보낼 때는 앞의 시도가 저장됐을 수 있어 받아 둔 값이 이 쓰기의 결과일 수 있다.
    private func retrying(
        unchanged: (@Sendable (HTTPLibrary) -> Bool)? = nil,
        _ exchange: @escaping @Sendable () async throws -> (status: Int, data: Data)
    ) async throws -> (status: Int, data: Data, retried: Bool) {
        var lastError: any Error = APIError.unreachable(.unknown)
        for attempt in 0...retryDelays.count {
            if attempt > 0 { try? await Task.sleep(for: retryDelays[attempt - 1]) }
            do {
                let check = attempt == 0 ? unchanged : nil
                let (status, data) = try await counted { try await library.whileWriting(unchanged: check, exchange) }
                if status >= 400 { await library.needsFetch() }
                guard status >= 500 else { return (status, data, attempt > 0) }
                lastError = ServerError.decode(status: status, data: data)
            } catch let error as AttachmentChangedElsewhere {
                // 보내지 않았다.
                sentCount -= 1
                throw error
            } catch {
                // 닿지 못함, HTTP가 아닌 답, 끊김. 모두 서버가 저장했는지 모른다.
                lastError = error
            }
        }
        throw lastError
    }
}

/// 버린 변경과 그때까지 서버가 받은 변경 수. 되살릴 때 그사이 다른 변경이 들어갔는지 본다.
struct DiscardedChange: Equatable, Sendable {
    let change: PendingChange
    fileprivate let sentCount: Int
}

/// 버린 뒤에 서버가 다른 변경을 받아, 버린 변경을 되살리지 않았다.
struct DiscardedChangeOutdated: Error, Equatable {}

extension PendingChange {
    /// 본문의 `change_id`만 바꾼 같은 변경. 남긴 시각은 그대로라 같은 사진의 순서가 바뀌지 않는다.
    /// 새 id라 서버가 앞의 본문과 바이트를 견주지 않으므로 다시 만든 JSON의 표기가 달라도 된다.
    func renamed(_ newId: PhotoChange.ID) throws -> PendingChange {
        // 서버의 거절이 아니라 파일을 그대로 남기는 실패라 저장소 오류로 던지지 않는다(시트가 "목록에서 뺐어요"라고 하지 않게).
        guard var json = try JSONSerialization.jsonObject(with: body) as? [String: Any], json["change_id"] != nil
        else { throw CocoaError(.fileReadCorruptFile) }
        json["change_id"] = newId
        return PendingChange(
            changeId: newId, method: method, path: path, body: try JSONSerialization.data(withJSONObject: json),
            photoIds: photoIds, savedAt: savedAt, isPlaceFill: isPlaceFill, attachmentIdsBefore: attachmentIdsBefore,
            unchangedFrom: unchangedFrom, fillsEmptyLocation: fillsEmptyLocation
        )
    }

    /// 메모나 링크를 더하는 변경이면 그 주인에게 지금 있는 메모나 링크의 id(`attachmentIdsBefore`). 다른 변경이면 nil이다.
    func attachmentIds(in library: HTTPLibrary) -> [String]? {
        guard method == .post, let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        switch path {
        case "/memos":
            guard let owner = Self.memoOwner(json) else { return nil }
            return library.memos.filter { $0.owner == owner }.map(\.id).sorted()
        case "/links":
            guard let id = json["photo_id"] as? String else { return nil }
            return library.links.filter { $0.photoId == id }.map(\.id).sorted()
        default:
            return nil
        }
    }

    private static func memoOwner(_ json: [String: Any]) -> AttachmentOwner? {
        if let id = json["photo_id"] as? String { return .photo(id) }
        if let day = json["day"] as? String { return .day(day) }
        return nil
    }

    /// `isApplied(to:)`에 태그, 메모, 링크, 인물, 비슷한 사진 묶음을 더했다. 사진이나 메모, 링크가 서버에서 없어졌으면 보내도 바꿀 수 없어 들어간 것으로 본다.
    /// 얼굴 이름 붙이기와 합치기는 값을 짐작하지 않고, 서버가 그 요청을 받아들이는 조건이 아직 맞는지로 본다.
    /// 메모와 링크를 더하는 요청은 서버가 id를 정해서, 남길 때 없던 것(`attachmentIdsBefore`)이 같은 글로 생겼으면 들어간 것으로 본다.
    func isApplied(in library: HTTPLibrary) -> Bool {
        let photos = Dictionary((library.photos + library.trashed.map(\.photo)).map { ($0.id, $0) }) { first, _ in first }
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return false }
        let parts = path.split(separator: "/").map(String.init)
        switch (method, parts.first, parts.count) {
        case (.patch, "photo-tags", 1):
            guard let ids = json["photo_ids"] as? [String], let adding = json["add_tag_ids"] as? [String],
                  let removing = json["remove_tag_ids"] as? [String] else { return false }
            // 없어진 태그는 붙일 수 없다. 서버가 404로 거절하고 아무것도 바꾸지 않는다.
            let tagIds = Set(library.tags.map(\.id))
            let attached = Set(library.photoTags.map { "\($0.photoId)/\($0.tagId)" })
            return ids.allSatisfy { id in
                guard photos[id] != nil else { return true }
                return adding.allSatisfy { !tagIds.contains($0) || attached.contains("\(id)/\($0)") }
                    && removing.allSatisfy { !attached.contains("\(id)/\($0)") }
            }
        case (.post, "temporary-tags", 2) where parts[1] == "remove":
            guard let uses = json["tags"] as? [[String: Any]] else { return false }
            let tagIds = Set(library.tags.map(\.id))
            return uses.allSatisfy { ($0["id"] as? String).map { !tagIds.contains($0) } ?? false }
        case (.post, "memos", 1):
            guard let body = json["body"] as? String, let owner = Self.memoOwner(json) else { return false }
            if case .photo(let id) = owner, photos[id] == nil { return true }
            // 같은 글이 남길 때부터 있었으면 이번 메모가 들어갔는지 모른다. 모르면 남겨서 사용자가 다시 보내 서버에 묻는다.
            guard let before = attachmentIdsBefore.map(Set.init) else { return false }
            return library.memos.contains { $0.owner == owner && $0.body == body && !before.contains($0.id) }
        case (.patch, "memos", 2):
            // 다른 곳에서 지웠다. 보내도 바꿀 수 없지만 쓴 글이 있으면 사용자가 버릴 때까지 남긴다(`lostTarget`).
            guard let memo = library.memos.first(where: { $0.id == parts[1] }) else { return writtenText == nil }
            return memo.body == json["body"] as? String
        case (.post, "memos", 3) where parts[2] == "remove":
            return !library.memos.contains { $0.id == parts[1] }
        case (.post, "links", 1):
            guard let id = json["photo_id"] as? String else { return false }
            guard photos[id] != nil else { return true }
            // 이름과 앱은 비어 있기 쉬워 그것만으로는 다른 기기가 더한 링크와 가리지 못한다. 주소도 견준다.
            // 서버가 더 다듬은 주소(점 경로, 따옴표, 한글 도메인)라 다르게 보이면 남긴다. 사용자가 다시 보내면 서버가 같은 id로 답한다.
            guard let before = attachmentIdsBefore.map(Set.init) else { return false }
            return library.links.contains {
                $0.photoId == id && !before.contains($0.id) && Self.matches($0, json)
            }
        case (.patch, "links", 2):
            guard let link = library.links.first(where: { $0.id == parts[1] }) else { return writtenText == nil }
            return Self.matches(link, json)
        case (.post, "links", 3) where parts[2] == "remove":
            return !library.links.contains { $0.id == parts[1] }
        case (.post, "faces", 2) where parts[1] == "name":
            // 서버는 모든 얼굴이 있고 이름이 없을 때만 붙이고, 하나라도 아니면 아무것도 바꾸지 않는다(`faces_changed`).
            // 그래서 이름 붙은 얼굴이 하나라도 있으면 이 요청이 들어갔거나, 다시 보내도 바뀌는 것이 없다.
            // 같은 사람이라고 고른 사람(`tag_id`)이 그사이 합쳐져 없어졌으면 서버가 404로 거절한다. 그것도 보낼 것이 없다.
            guard let ids = json["face_ids"] as? [String] else { return false }
            if let tagId = json["tag_id"] as? String, !library.tags.contains(where: { $0.id == tagId }) { return true }
            let faces = Dictionary(library.faces.map { ($0.id, $0) }) { first, _ in first }
            return !ids.allSatisfy { faces[$0].map { $0.tagId == nil } ?? false }
        case (.post, "faces", 2) where parts[1] == "unname":
            // 서버는 모든 얼굴이 아직 그 사람일 때만 떼고, 하나라도 아니면 아무것도 바꾸지 않는다(`faces_changed`).
            // 그래서 그 사람이 아닌 얼굴이 하나라도 있으면 이 요청이 들어갔거나, 다시 보내도 바뀌는 것이 없다. 사람이 없어졌으면 404다.
            guard let ids = json["face_ids"] as? [String], let tagId = json["tag_id"] as? String else { return false }
            if !library.tags.contains(where: { $0.id == tagId }) { return true }
            let faces = Dictionary(library.faces.map { ($0.id, $0) }) { first, _ in first }
            return !ids.allSatisfy { faces[$0].map { $0.tagId == tagId } ?? false }
        case (.post, "similar-groups", 2) where parts[1] == "manual":
            // 고른 사진이 모두 한 묶음에 그 대표로 있으면 들어간 것이다. 없는 사진이 있으면 서버가 404로 거절해 보낼 것이 없다.
            guard let ids = json["photo_ids"] as? [String], let cover = json["cover_photo_id"] as? String else { return false }
            if ids.contains(where: { photos[$0] == nil }) { return true }
            let groupIds = Set(library.similarMembers.filter { ids.contains($0.photoId) }.map(\.groupId))
            guard groupIds.count == 1, let groupId = groupIds.first,
                  library.similarMembers.filter({ $0.groupId == groupId }).count == ids.count else { return false }
            return library.similarGroups.contains { $0.id == groupId && $0.coverPhotoId == cover }
        case (.patch, "similar-groups", 2):
            // 묶음이 없어졌으면 서버가 404로 거절해 보낼 것이 없다. 있으면 보낸 값이 그대로인지 본다.
            guard let group = library.similarGroups.first(where: { $0.id == parts[1] }) else { return true }
            let stacked = json["stacked"] as? Bool
            let cover = json["cover_photo_id"] as? String
            return (stacked.map { $0 == group.stacked } ?? true) && (cover.map { $0 == group.coverPhotoId } ?? true)
        case (.post, "similar-groups", 4) where parts[2] == "members" && parts[3] == "remove":
            guard let id = json["photo_id"] as? String else { return false }
            return !library.similarMembers.contains { $0.groupId == parts[1] && $0.photoId == id }
        case (.post, "people", 3) where parts[2] == "merge":
            // 합치면 앞사람이 없어진다. 둘 중 하나라도 없으면 서버가 404로 거절해 다시 보내도 바뀌는 것이 없다.
            guard let into = json["into"] as? String else { return false }
            let tagIds = Set(library.tags.map(\.id))
            return !tagIds.contains(parts[1]) || !tagIds.contains(into)
        default:
            return isApplied(to: photos)
        }
    }

    /// 서버는 받은 주소를 `URL.parse(...).href`로 바꿔 저장한다(api/src/routes/library.ts `webUrl`).
    /// 보낸 글자 그대로 비교하면 "https://naver.com"과 저장된 "https://naver.com/"이 달라 그 사진의 쓰기가 계속 막힌다.
    private static func matches(_ link: PhotoLink, _ json: [String: Any]) -> Bool {
        guard let url = json["url"] as? String else { return false }
        let sameURL = isSameAddress(url, link.url.absoluteString)
        return sameURL && link.label == json["label"] as? String && link.app == json["app"] as? String
    }

    /// 보낸 주소와 저장된 주소가 같은지. 둘 다 읽지 못하면 nil끼리 같다고 보지 않는다. 그러면 고치지 못한 링크의 파일을 지운다.
    static func isSameAddress(_ sent: String, _ stored: String) -> Bool {
        if sent == stored { return true }
        guard let sent = serverForm(sent), let stored = serverForm(stored) else { return false }
        return sent == stored
    }

    /// 서버가 저장하는 모양에 맞춘다. scheme과 호스트는 소문자, 기본 포트는 빼고, 빈 경로는 "/".
    /// 한글과 공백의 % 바꾸기는 `URL(string:)`이 서버와 같이 한다. 경로와 쿼리의 대소문자는 서버도 그대로 둔다.
    private static func serverForm(_ address: String) -> String? {
        guard let url = URL(string: address), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let scheme = parts.scheme?.lowercased()
        parts.scheme = scheme
        parts.percentEncodedHost = parts.percentEncodedHost?.lowercased()
        if (scheme == "https" && parts.port == 443) || (scheme == "http" && parts.port == 80) { parts.port = nil }
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        return parts.string
    }

    /// 서버의 지금 값이 이 변경을 한 뒤의 값과 같은지. 같으면 이미 들어갔거나, 보내도 바뀌는 것이 없다.
    /// 서버에서 없어진(완전히 지운) 사진은 보내도 바꿀 수 없어 들어간 것으로 본다. 모르는 요청이나 값이면 들어가지 않은 것으로 본다.
    func isApplied(to photos: [Photo.ID: Photo]) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return false }
        switch (method, path) {
        case (.post, "/photos/trash"), (.post, "/photos/restore"):
            guard let ids = json["photo_ids"] as? [String] else { return false }
            let trashing = path == "/photos/trash"
            return ids.allSatisfy { id in photos[id].map { ($0.deletedAt != nil) == trashing } ?? true }
        case (.post, "/photos/live-off"), (.post, "/photos/live-on"):
            guard let ids = json["photo_ids"] as? [String] else { return false }
            // 끄기는 영상이 보이지 않으면 들어간 것이다. 켜기는 끈 표시가 없으면 켜졌거나 영상이 지워져 켤 수 없는 것이다.
            let turningOn = path == "/photos/live-on"
            return ids.allSatisfy { id in photos[id].map { turningOn ? !$0.canTurnLiveVideoOn : !$0.hasLiveVideo } ?? true }
        case (.patch, "/photos"):
            guard let items = json["photos"] as? [[String: Any]] else { return false }
            return items.allSatisfy { item in
                guard let id = item["id"] as? String, let set = item["set"] as? [String: Any] else { return false }
                guard let photo = photos[id] else { return true }
                return set.allSatisfy { Self.matches(photo, key: $0.key, value: $0.value) }
            }
        default:
            return false
        }
    }

    /// 메모나 링크를 고치는 변경인데 그 메모나 링크가 서버에서 없어졌다.
    func lostTarget(in library: HTTPLibrary) -> Bool {
        guard method == .patch else { return false }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 2 else { return false }
        switch parts[0] {
        case "memos": return !library.memos.contains { $0.id == parts[1] }
        case "links": return !library.links.contains { $0.id == parts[1] }
        default: return false
        }
    }

    /// 보내지 않기로 표시한 같은 변경(`heldBack`).
    func held() -> PendingChange {
        var held = self
        held.heldBack = true
        return held
    }

    /// 사용자의 수정에 밀려나도 되는 변경. 채우기 표시가 있고, 본문도 빈 장소 이름 칸에 찾은 이름을 쓰기만 하는 모양이다.
    /// 표시만 믿지 않고 모양도 보는 것은, 채우기가 사용자의 변경 id를 넘겨받아 다른 칸을 실은 파일을 지우지 않으려는 것이다.
    var yieldsToUser: Bool {
        guard isPlaceFill == true, method == .patch, path == "/photos",
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let items = json["photos"] as? [[String: Any]], !items.isEmpty else { return false }
        return items.allSatisfy { item in
            guard let set = item["set"] as? [String: Any], !set.isEmpty else { return false }
            return set.allSatisfy { Self.placeKeys.contains($0.key) && $0.value is String }
        }
    }

    /// 위치 없는 사진에만 장소를 넣는 변경인지. 표시(`fillsEmptyLocation`)가 없는 예전 빌드의 파일도 본문의 모든 사진이
    /// `location_override`에 좌표를 쓰면 같이 본다. 앱이 좌표를 쓰는 길은 위치 없는 사진에 장소를 빌려 오거나 넣을 때뿐이다.
    /// 되돌리기처럼 `location_override`를 비우는 본문은 해당하지 않는다.
    var fillsEmptyLocationByShape: Bool {
        if fillsEmptyLocation == true { return true }
        guard method == .patch, path == "/photos",
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let items = json["photos"] as? [[String: Any]], !items.isEmpty else { return false }
        return items.allSatisfy { item in
            guard let set = item["set"] as? [String: Any], let point = set["location_override"] as? [String: Any] else { return false }
            return point["lat"] is Double && point["lng"] is Double
        }
    }

    /// 이 채우기가 쓰는 칸이 서버에서 모두 비어 있는지. 사진이 없으면 false다.
    func fillsOnlyEmpty(in photos: [Photo.ID: Photo]) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let items = json["photos"] as? [[String: Any]] else { return false }
        return items.allSatisfy { item in
            guard let id = item["id"] as? String, let photo = photos[id], let set = item["set"] as? [String: Any] else { return false }
            return set.keys.allSatisfy { key in
                switch key {
                case "place_name": photo.placeName == nil
                case "place_detail": photo.placeDetail == nil
                default: false
                }
            }
        }
    }

    private static let placeKeys: Set<String> = ["place_name", "place_detail"]

    /// `change`가 이 변경이 바꾸는 사진과 값을 모두 다시 정하는지. 그러면 이 변경의 값은 보낼 필요가 없다.
    func isCovered(by change: PendingChange) -> Bool {
        guard method == change.method, path == change.path, photoIds.isSubset(of: change.photoIds) else { return false }
        switch (method, path) {
        case (.post, "/photos/trash"), (.post, "/photos/restore"), (.post, "/photos/live-off"), (.post, "/photos/live-on"):
            return true
        case (.patch, "/photos"):
            guard let mine = Self.setKeys(in: body), let theirs = Self.setKeys(in: change.body) else { return false }
            return mine.allSatisfy { id, keys in keys.isSubset(of: theirs[id] ?? []) }
        case (.patch, "/photo-tags"):
            // 같은 사진의 같은 태그를 다시 붙이거나 떼기로 고른 것이다.
            guard let mine = Self.tagIds(in: body), let theirs = Self.tagIds(in: change.body) else { return false }
            return mine.isSubset(of: theirs)
        case (.patch, _) where path.hasPrefix("/memos/") || path.hasPrefix("/links/"):
            // 같은 메모나 링크의 글을 다시 정했다. 경로에 그 id가 있다.
            return true
        case (.post, "/faces/name"), (.post, "/faces/unname"):
            // 같은 얼굴에 다른 이름을 다시 골랐거나 다시 뗐다. 순서 키에 얼굴(`face:id`)이 들어 있어 얼굴이 모두 겹친다.
            return true
        case (.post, _) where path.hasPrefix("/people/") && path.hasSuffix("/merge"):
            // 같은 사람을 다시 합치기로 골랐다. 경로에 그 사람이 있다.
            return true
        default:
            return false
        }
    }

    private static func tagIds(in body: Data) -> Set<Tag.ID>? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let adding = json["add_tag_ids"] as? [String], let removing = json["remove_tag_ids"] as? [String] else { return nil }
        return Set(adding + removing)
    }

    private static func setKeys(in body: Data) -> [Photo.ID: Set<String>]? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let items = json["photos"] as? [[String: Any]] else { return nil }
        var keys: [Photo.ID: Set<String>] = [:]
        for item in items {
            guard let id = item["id"] as? String, let set = item["set"] as? [String: Any] else { return nil }
            keys[id] = Set(set.keys)
        }
        return keys
    }

    private static func matches(_ photo: Photo, key: String, value: Any) -> Bool {
        switch key {
        case "folder_id": return value as? String == photo.folderId
        case "favorite": return value as? Bool == photo.favorite
        case "taken_at_override":
            if value is NSNull { return photo.takenAtOverride == nil }
            guard let text = value as? String, let date = ISO8601DateFormatter().date(from: text) else { return false }
            return photo.takenAtOverride.map { Int($0.timeIntervalSince1970) == Int(date.timeIntervalSince1970) } ?? false
        case "place_detail":
            if value is NSNull { return photo.placeDetail == nil }
            return value as? String == photo.placeDetail
        case "place_name":
            if value is NSNull { return photo.placeName == nil }
            return value as? String == photo.placeName
        case "edit_json":
            // 보낸 글자는 앱이 정규화한 것이라 서버의 글자와 같아야 하지만, 푼 값으로 견줘 표기 차이에 막히지 않게 한다.
            if value is NSNull { return photo.editJson == nil }
            guard let json = value as? String, case .edited(let sent) = PhotoEdit.read(json),
                  case .edited(let stored) = PhotoEdit.read(photo.editJson) else { return false }
            return sent.normalizedJSON == stored.normalizedJSON
        case "location_override":
            if value is NSNull { return photo.locationOverride == nil }
            guard let location = value as? [String: Any], let lat = location["lat"] as? Double, let lng = location["lng"] as? Double
            else { return false }
            return photo.locationOverride == Coordinate(lat: lat, lng: lng)
        default:
            return false
        }
    }
}

import CryptoKit
import Foundation
import os

/// 장부의 특징값(`FeaturePrintAnalyzer`)으로 비슷한 사진을 묶어 서버에 올린다(`POST /similar-groups`). 사진은 바꾸지 않는다.
///
/// - 찍은 시각으로 나눈 덩어리(`SimilarPhotoFinder.sessions`)마다 통째로 다시 묶는다. 서버는 보낸 사진이 한 장이라도 든 자동 묶음을
///   보내지 않은 구성원까지 지우므로, 묶음 하나가 두 요청에 걸치면 뒤 요청이 앞 요청의 묶음을 지운다. 그래서 요청은 묶음 단위로 자른다.
/// - 덩어리를 올리면 그 사진들을 장부에 `sentStep`으로, 덩어리의 사진 목록 해시와 함께 적는다. 새 특징값이 생기거나, 사진이 들고 나거나,
///   기준값을 바꾸면 해시나 버전이 달라져 그 덩어리만 다시 올린다.
/// - 덩어리의 사진을 모두 계산하기 전에는 올리지 않는다(계산할 수 없다고 적은 사진은 끝난 것으로 본다).
///   이어서 실패해 끝난 것으로 본 사진은 빼고 보낸다. 그 사진이 서버의 묶음에 들어 있으면 덩어리를 보내지 않고 그 묶음을 둔다. 장부가 빈 채로(다시 설치, 분석 버전 변경) 계산을 마친 일부만 보내면
///   서버가 온전한 묶음을 통째로 지우고 일부로 바꾼다. 그래서 그리드에서 아직 보지 않은(썸네일이 없는) 사진이 있는 덩어리는
///   그 사진을 계산할 때까지 서버의 묶음을 그대로 둔다.
/// - 직접 묶거나 손댄 묶음(`manual`), 푼 묶음, 다시 추천 안 함으로 한 묶음의 사진은 넣지 않는다. 서버도 지키지만 앱도 건너뛴다(소유자 결정).
///   다시 추천 안 함 뒤에 가져온 사진이 그 묶음과 30분 안에 찍혔으면 그 묶음의 사진도 넣어, 새 사진과 묶이면 정리 탭에 다시 보이게 한다(`SimilarLibrary.candidates`).
/// - 서버에 닿지 못하면 그 자리에서 멈추고 다음에 앱이 앞으로 올 때 다시 한다. 서버가 요청을 거절하면(400, 413) 그 요청만 남기고 다음으로 간다.
/// - 하루 쓰기 예산(`WriteBudget`)을 얼굴, 흐림, 사본 짝과 함께 쓴다. 묶음이 갈리지 않게 요청 단위로 확인하고, 모자라면 그 자리에서 멈춰 다음 날 이어서 한다.
///   이미 올린 적 있는 덩어리(사진을 지우거나 되돌려 다시 묶을 것)를 처음 올리는 덩어리보다 먼저 보낸다. 얼굴과 흐림이 남겨 두는 몫(`similarReserve`)도 쓴다.
///   소유자가 지운 사진이 정리 탭의 묶음에 며칠씩 남지 않게 하려는 것이다. 거절된 요청은 돌려받고, 답을 못 받은 요청은 쓴 것으로 둔다.
/// - 장 수를 확인받지 않는다. 사진의 값이 아니라 폰이 계산한 보이는 방식이고, 서버도 확인하지 않는다(소유자 결정).
actor SimilarUploader {
    static let sentStep = "featureprint.grouped"
    /// 한 요청에 넣는 사진 수. 서버는 5,000장까지 받는다.
    /// 서버가 읽는 행은 요청마다 "서버의 자동 묶음 구성원 수 × 요청의 사진 수"라 나눠 보내도 합은 같다. 그래도 작게 두는 까닭은 둘이다.
    /// 요청 하나가 쓰는 행이 가장 커도 16,010행(구성원 2,000 + 지우는 구성원 2,000, 묶음 1,000 + 지우는 묶음 1,000)으로 예산 안쪽이라 다른 올리기가 쓴 날에도 들어가고, 요청 하나가 서버에서 오래 걸려 답을 못 받고 다시 보내는 일이 준다.
    /// 앱이 2,000장 계산할 때마다 올려서(`AnalysisRunner.similarEvery`) 평소 요청은 이보다 작다.
    static let maxPhotos = 2_000

    private static let log = Logger(subsystem: "com.chaenpics", category: "SimilarUploader")

    private let ledger: AnalysisLedger
    private let rule: @Sendable () -> SimilarRule
    private let library: @Sendable () async throws -> SimilarLibrary
    private let send: @Sendable (_ upload: SimilarUpload, _ changeId: PhotoChange.ID) async throws -> SavedSimilarGroups
    private let maxPhotos: Int
    private let budget: DailyAllowance?

    init(
        ledger: AnalysisLedger, rule: @escaping @Sendable () -> SimilarRule, maxPhotos: Int = maxPhotos, budget: DailyAllowance? = nil,
        library: @escaping @Sendable () async throws -> SimilarLibrary,
        send: @escaping @Sendable (_ upload: SimilarUpload, _ changeId: PhotoChange.ID) async throws -> SavedSimilarGroups
    ) {
        self.ledger = ledger
        self.rule = rule
        self.maxPhotos = maxPhotos
        self.budget = budget
        self.library = library
        self.send = send
    }

    /// 다시 묶어야 할 덩어리를 모두 올린다. 서버에 닿지 못하거나 취소되면 그 자리에서 멈춘다.
    func upload() async -> SimilarUploadReport {
        var report = SimilarUploadReport()
        guard let library = try? await library() else {
            report.isStopped = true
            report.unsent = nil
            return report
        }
        let rule = rule()
        let version = Self.version(rule)
        // 남길 한 장을 흔들림으로도 고르니 선명도까지 잰 사진만 계산을 마친 것으로 본다.
        // 계산할 수 없다고 적은 사진(`AnalysisQueue.unreadableStep`)도 끝난 것으로 본다. 기다리면 그 덩어리는 영영 묶이지 않는다.
        // 그 사진은 특징값이 없어 묶음에 들지 않고 혼자인 사진으로 보낸다.
        // 폰에서 이어서 실패해 끝난 것으로 본 사진(`AnalysisQueue.failureLimit`)은 묶음에서 빼기만 한다. 아래 덩어리마다 본다.
        let givenUp = await gaveUp(FeaturePrintAnalyzer.step, FeaturePrintAnalyzer.version)
            .union(gaveUp(SharpnessAnalyzer.step, SharpnessAnalyzer.version))
        let computed = await ledger.done(step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version)
            .intersection(ledger.done(step: SharpnessAnalyzer.step, version: SharpnessAnalyzer.version))
            .union(ledger.done(step: AnalysisQueue.unreadableStep, version: AnalysisQueue.unreadableVersion))
            .union(givenUp)
        let onServer = Set(library.members.map(\.photoId))
        let photos = library.candidates(window: rule.window)
        let byId = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        let sent = await ledger.results(step: Self.sentStep, version: version)
        // 서버가 요청의 사진이 든 자동 묶음을 지울 때 함께 지우는 구성원 수. 쓰는 행을 셀 때 쓴다.
        let autoGroups = Set(library.groups.filter { $0.origin == .auto }.map(\.id))
        let autoMembers = library.members.filter { autoGroups.contains($0.groupId) }
        let groupOf = Dictionary(autoMembers.map { ($0.photoId, $0.groupId) }) { first, _ in first }
        let groupSizes = Dictionary(grouping: autoMembers, by: \.groupId).mapValues(\.count)
        let replacing = { (photoIds: [Photo.ID]) -> (members: Int, groups: Int) in
            let touched = Set(photoIds.compactMap { groupOf[$0] })
            return (touched.reduce(0) { $0 + (groupSizes[$1] ?? 0) }, touched.count)
        }

        // 이미 올린 적 있는 덩어리(`regroups`)가 먼저다. 처음 분석이 밀려 있어도 다시 묶을 덩어리가 그날 예산을 먼저 쓴다.
        var regroups: [(session: [Photo.ID], hash: Data, dropped: [Photo.ID])] = []
        var firsts: [(session: [Photo.ID], hash: Data, dropped: [Photo.ID])] = []
        for session in SimilarPhotoFinder.sessions(photos.map { ($0.id, $0.takenAt) }, window: rule.window) {
            let hash = Self.hash(session)
            guard session.contains(where: { sent[$0] != hash }) else { continue }
            let uncomputed = session.count(where: { !computed.contains($0) })
            guard uncomputed == 0 else {
                report.waiting += uncomputed
                continue
            }
            // 끝난 것으로 본 사진이 서버의 묶음(다른 기기가 계산한 것)에 들어 있으면 덩어리를 보내지 않는다.
            // 보내면 서버가 그 묶음을 통째로 지우는데, 이 폰은 그 사진을 계산하지 못해 다시 묶지 못한다.
            let dropped = session.filter(givenUp.contains)
            guard !dropped.contains(where: onServer.contains) else { continue }
            let item = (session: session.filter { !dropped.contains($0) }, hash: hash, dropped: dropped)
            if session.contains(where: { sent[$0] != nil }) { regroups.append(item) } else { firsts.append(item) }
        }
        let ordered = regroups + firsts

        var pending = Pending()
        for (index, (session, hash, dropped)) in ordered.enumerated() {
            // 다시 묶기를 다 담았으면 처음 올리기를 담기 전에 내보낸다. 섞으면 예산이 모자란 날 다시 묶기까지 함께 밀린다.
            if index == regroups.count, index > 0, !pending.photoIds.isEmpty {
                let unsent = pending.photoIds.count + firsts.reduce(0) { total, item in total + item.session.count { sent[$0] != item.hash } }
                guard await deliver(&pending, version: version, replacing: replacing, &report) else {
                    report.unsent = unsent
                    return report
                }
            }
            let vectors = await ledger.results(step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version, of: session)
            let scores = await ledger.results(step: SharpnessAnalyzer.step, version: SharpnessAnalyzer.version, of: session)
            let candidates = session.compactMap { id -> SimilarCandidate? in
                guard let photo = byId[id], let vector = vectors[id].flatMap(FeaturePrintAnalyzer.decode) else { return nil }
                return SimilarCandidate(
                    id: id, takenAt: photo.takenAt, vector: vector, area: photo.width * photo.height, hasExif: photo.exifJson != nil,
                    sharpness: scores[id].flatMap(SharpnessAnalyzer.decode)
                )
            }
            let groups = SimilarPhotoFinder.groups(in: candidates, rule: rule)
            let grouped = Set(groups.flatMap { $0.members.map(\.photoId) })
            // 묶음과 혼자인 사진을 쪼갤 수 없는 조각으로 보고 요청에 담는다. 특징값을 읽지 못한 사진도 함께 적어 다시 읽지 않는다.
            // 묶는 계산은 덩어리 전체로 하되, 같은 해시로 이미 올린 조각은 빼고 보낸다. 큰 덩어리가 요청 여럿으로 나뉘어 예산이 모자란 날,
            // 다음 날 앞 요청부터 다시 보내면 날마다 같은 앞 요청에 예산을 다 써서 뒤 요청이 영영 못 간다. 조각은 묶음 하나라 서버의 다른 묶음을 건드리지 않는다.
            let atoms = (groups.map { Atom(photoIds: $0.members.map(\.photoId), group: $0) }
                + session.filter { !grouped.contains($0) }.map { Atom(photoIds: [$0], group: nil) })
                .filter { atom in atom.photoIds.contains { sent[$0] != hash } }
            for (at, atom) in atoms.enumerated() {
                if pending.photoIds.count + atom.photoIds.count > maxPhotos {
                    // 이 요청과 아직 담지 않은 조각, 뒤의 덩어리. 멈추면 모두 서버에 올라가지 않은 채 남는다. 이미 올린 사진은 세지 않는다.
                    let unsent = pending.photoIds.count + atoms[at...].reduce(0) { $0 + $1.photoIds.count }
                        + ordered[(index + 1)...].reduce(0) { total, item in total + item.session.count { sent[$0] != item.hash } }
                    guard await deliver(&pending, version: version, replacing: replacing, &report) else {
                        report.unsent = unsent
                        return report
                    }
                }
                pending.add(atom, hash: hash)
            }
            // 뺀 사진도 같은 덩어리로 올린 것으로 적는다. 적지 않으면 그 덩어리를 올릴 때마다 다시 보낸다.
            for id in dropped { pending.hashes[id] = hash }
        }
        if !pending.photoIds.isEmpty {
            let unsent = pending.photoIds.count
            if !(await deliver(&pending, version: version, replacing: replacing, &report)) { report.unsent = unsent }
        } else if !pending.hashes.isEmpty {
            // 조각을 모두 올렸고 뺀 사진만 남았다. 보낼 것은 없지만 적어야 그 덩어리를 다시 보지 않는다.
            await mark(pending, version: version)
        }
        return report
    }

    /// 그 계산이 이어서 실패해 폰이 끝난 것으로 본 사진.
    private func gaveUp(_ step: String, _ version: String) async -> Set<Photo.ID> {
        let failures = await ledger.results(step: AnalysisQueue.failureStep(step), version: version)
        return Set(failures.compactMap { AnalysisQueue.Failure($0.value)?.gaveUp == true ? $0.key : nil })
    }

    /// 장부의 버전. 특징값 계산이나 묶는 값, 남길 한 장을 고르는 선명도 계산이 바뀌면 모든 덩어리를 다시 올린다.
    static func version(_ rule: SimilarRule) -> String {
        "\(FeaturePrintAnalyzer.version)|\(SharpnessAnalyzer.version)|\(rule.key)"
    }

    /// 덩어리의 사진 목록. 사진이 들거나 나면 달라진다.
    static func hash(_ session: [Photo.ID]) -> Data {
        Data(SHA256.hash(data: Data(session.joined(separator: "\n").utf8)))
    }

    /// 묶음을 가르지 않는 한 조각.
    private struct Atom {
        let photoIds: [Photo.ID]
        let group: SimilarUpload.Group?
    }

    /// 다음 요청에 담을 것.
    private struct Pending {
        var photoIds: [Photo.ID] = []
        var groups: [SimilarUpload.Group] = []
        var hashes: [Photo.ID: Data] = [:]

        mutating func add(_ atom: Atom, hash: Data) {
            photoIds += atom.photoIds
            if let group = atom.group { groups.append(group) }
            for id in atom.photoIds { hashes[id] = hash }
        }
    }

    /// 요청 하나를 보내고 비운다. 멈춰야 하면(닿지 못함, 취소, 화면이 낡음, 사진이 없어짐, 오늘 예산이 모자람) false다.
    /// `replacing`은 요청의 사진이 든 서버의 자동 묶음 구성원과 묶음 수다. 서버가 지우고 다시 쓰는 행으로 센다.
    private func deliver(
        _ pending: inout Pending, version: String, replacing: ([Photo.ID]) -> (members: Int, groups: Int),
        _ report: inout SimilarUploadReport
    ) async -> Bool {
        defer { pending = Pending() }
        guard !Task.isCancelled else {
            report.isStopped = true
            return false
        }
        let members = pending.groups.reduce(0) { $0 + $1.members.count }
        let old = replacing(pending.photoIds)
        let cost = WriteBudget.similar(members: members, replacing: old.members, groups: pending.groups.count + old.groups)
        guard let ticket = WriteBudget.take(budget, cost) else {
            report.isDeferred = true
            return false
        }
        do {
            let saved = try await send(SimilarUpload(photoIds: pending.photoIds, groups: pending.groups), PhotoChange.newId())
            report.sentPhotos += pending.photoIds.count
            report.groups += pending.groups.count
            report.skipped += saved.skippedPhotoIds
            await mark(pending, version: version)
            return true
        } catch let error where FaceUploader.isRejection(error) {
            // 앱이 서버의 규칙과 다른 요청을 만들었다. 적지 않아 다음에 다시 해 보고, 뒤의 덩어리가 막히지 않게 넘어간다.
            let count = pending.photoIds.count
            Self.log.error("서버가 비슷한 사진 \(count)장을 거절했다: \(String(describing: error))")
            budget?.giveBack(ticket)
            report.rejected += count
            return true
        } catch {
            // 서버에 닿지 못했거나, 그사이 사진이 없어지거나 지우는 중이다. 다음에 목록을 다시 읽고 처음부터 한다.
            if WriteBudget.wroteNothing(error) { budget?.giveBack(ticket) }
            report.isStopped = true
            return false
        }
    }

    private func mark(_ pending: Pending, version: String) async {
        do {
            for (hash, ids) in Dictionary(grouping: pending.hashes.keys, by: { pending.hashes[$0]! }) {
                try await ledger.record(ids.sorted(), step: Self.sentStep, version: version, result: hash)
            }
        } catch {
            // 다음에 같은 덩어리를 또 올린다. 서버는 같은 묶음으로 바꿀 뿐이다.
            Self.log.error("올린 비슷한 사진 \(pending.photoIds.count)장을 장부에 적지 못했다")
        }
    }
}

/// 묶을 때 저장소에서 읽는 것.
struct SimilarLibrary: Sendable {
    let photos: [Photo]
    let groups: [SimilarGroup]
    let members: [SimilarMember]
    /// 정리 화면에서 다시 추천 안 함으로 한 묶음과 그 시각.
    let dismissedGroups: [SimilarGroup.ID: Date]

    /// 묶을 사진. 사진, 라이브 포토, 필름 스캔만이다. 동영상과 스크린샷은 정리 화면이 따로 모은다.
    /// RAW와 함께 찍은 사진은 표지 한 장만 넣는다. 둘은 이미 한 칸이고, 넣으면 늘 서로 가장 비슷한 사진이 된다.
    /// 사용자가 정한 묶음(직접 묶거나 손댄 것, 다시 추천 안 함)의 사진은 다시 계산해도 넣지 않는다. 다만 다시 추천 안 함 뒤에 가져온 사진이
    /// 그 묶음과 `window` 안에 찍혔으면 그 묶음의 사진도 넣어 함께 다시 묶는다(`reopened`).
    func candidates(window: TimeInterval) -> [Photo] {
        let photos = photos.bundleGroups.map { $0[0] }.filter { [.photo, .live, .filmScan].contains($0.kind) }
        let chosen = Set(groups.filter { $0.origin == .manual || !$0.stacked }.map(\.id))
        let chosenPhotos = Set(members.filter { chosen.contains($0.groupId) }.map(\.photoId))
        let free = photos.filter { !chosenPhotos.contains($0.id) }
        let hidden = Set(dismissedGroups.keys).subtracting(reopened(among: free, window: window))
        let hiddenPhotos = Set(members.filter { hidden.contains($0.groupId) }.map(\.photoId))
        return free.filter { !hiddenPhotos.contains($0.id) }
    }

    /// 다시 추천 안 함으로 한 묶음 중, 그 뒤에 가져온 휴지통 밖의 사진이 묶음의 어느 한 장과 `window` 안에 찍힌 것.
    /// 그 사진은 다른 다시 추천 안 함 묶음에 있으면 세지 않는다. 그 묶음에 남아 새 묶음에 들어가지 못해서다(서버의 `RESURFACED`와 같다).
    /// 그 덩어리만 사진 목록이 달라져 다시 계산된다. 서버는 숨긴 묶음이 통째로 새 사진과 한 묶음이 됐을 때만 바꾸고, 아니면 그대로 둔다.
    /// 기준값만 바꾸거나 옛 사진을 복구하면 가져온 때가 그 전이라 여기 들지 않는다.
    /// 묶음 전체의 시간 범위가 아니라 구성원마다 앞뒤 `window`를 본다. 긴 묶음의 한가운데에서 멀리 떨어진 사진으로 헛되이 다시 계산하지 않는다.
    /// 늦게 가져온 사진을 찍은 때 순으로 두고 구성원마다 그 범위만 찾아서(이분 탐색), 구성원마다 모든 사진을 훑지 않는다.
    private func reopened(among photos: [Photo], window: TimeInterval) -> Set<SimilarGroup.ID> {
        guard let earliest = dismissedGroups.values.min() else { return [] }
        let hiddenPhotos = Set(members.filter { dismissedGroups[$0.groupId] != nil }.map(\.photoId))
        let late = photos.filter { $0.deletedAt == nil && $0.importedAt > earliest && !hiddenPhotos.contains($0.id) }
            .sorted { $0.takenAt < $1.takenAt }
        guard !late.isEmpty else { return [] }
        let takenAt = Dictionary(photos.map { ($0.id, $0.takenAt) }) { first, _ in first }
        var found: Set<SimilarGroup.ID> = []
        for member in members {
            guard let since = dismissedGroups[member.groupId], !found.contains(member.groupId), let time = takenAt[member.photoId] else { continue }
            let from = time.addingTimeInterval(-window), to = time.addingTimeInterval(window)
            // `from`보다 먼저 찍은 사진의 수. 그 자리부터 `to`까지만 본다.
            var low = 0, high = late.count
            while low < high {
                let middle = (low + high) / 2
                if late[middle].takenAt < from { low = middle + 1 } else { high = middle }
            }
            if late[low...].prefix(while: { $0.takenAt <= to }).contains(where: { $0.importedAt > since }) { found.insert(member.groupId) }
        }
        return found
    }

    static func load(from repository: any PhotoRepository) async throws -> SimilarLibrary {
        async let photos = repository.allPhotos()
        async let groups = repository.similarGroups()
        async let members = repository.similarMembers()
        async let dismissed = repository.dismissedCleanupItems()
        return try await SimilarLibrary(
            photos: photos, groups: groups, members: members,
            dismissedGroups: Dictionary(
                dismissed.filter { $0.id.kind == .similarGroup }.map { ($0.id.targetId, $0.dismissedAt) }
            ) { first, _ in first }
        )
    }
}

/// 한 번 올린 결과. 테스트가 본다.
struct SimilarUploadReport: Equatable, Sendable {
    /// 올린 사진 수(`photo_ids`).
    var sentPhotos = 0
    /// 올린 묶음 수.
    var groups = 0
    /// 서버가 넣지 않은 사진.
    var skipped: [Photo.ID] = []
    /// 덩어리의 다른 사진을 아직 계산하지 않아 올리지 않은, 계산 안 된 사진 수.
    var waiting = 0
    /// 서버가 거절한 요청의 사진 수.
    var rejected = 0
    /// 서버에 닿지 못했거나 취소되어 남은 덩어리가 있다.
    var isStopped = false
    /// 오늘 쓰기 예산이 모자라 남은 덩어리가 있다.
    var isDeferred = false
    /// 계산은 마쳤는데 멈춰서(예산, 닿지 못함, 취소) 이번에 올리지 못한 덩어리의 사진 수. 목록을 읽지 못해 모르면 nil이다.
    var unsent: Int? = 0
}

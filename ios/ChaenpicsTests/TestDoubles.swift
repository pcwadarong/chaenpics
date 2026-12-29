import Foundation
import Testing
import UIKit
@testable import Chaenpics

extension Loader {
    var isFailed: Bool {
        if case .failed = state { true } else { false }
    }
}

/// 부른 순서대로 번호를 받고, 그 번호가 열릴 때까지 기다린다.
actor Gate {
    private(set) var calls = 0
    private var opened: Set<Int> = []

    func enter() async -> Int {
        calls += 1
        let call = calls
        // 시간 제한에 걸린 테스트가 끝나도록 취소되면 나간다.
        while !opened.contains(call), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
        return call
    }

    func open(_ call: Int) { opened.insert(call) }

    func waitForCalls(_ count: Int) async {
        while calls < count, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
    }
}

/// 부른 순서대로 사진 id를 적어 둔다.
actor IdLog {
    private(set) var ids: [String] = []

    func append(_ id: String) { ids.append(id) }
}

actor Counter {
    private(set) var count = 0

    func next() -> Int {
        count += 1
        return count
    }
}

/// 사본 묶음 읽기가 어떻게 실패하는지. nil이면 실패하지 않는다.
actor CopyGroupsServer {
    private(set) var failure: (any Error)?
    func set(unreachable: Bool) { failure = unreachable ? APIError.unreachable(.notConnectedToInternet) : nil }
    func set(failure: (any Error)?) { self.failure = failure }
}

/// 다시 추천 안 함(true)이나 되돌리기(false)가 실패할 짝. 차례가 아니라 무엇을 보냈는지로 정해서, 여러 묶음을 함께 보내도 같은 짝만 실패한다.
actor FailingDismissals {
    private struct Choice: Hashable { let isDismissed: Bool, id: DismissedCleanupItem.ID }
    private var choices: Set<Choice> = []
    func set(_ choices: [(isDismissed: Bool, id: DismissedCleanupItem.ID)]) { self.choices = Set(choices.map { Choice(isDismissed: $0.isDismissed, id: $0.id) }) }
    func fails(_ isDismissed: Bool, _ id: DismissedCleanupItem.ID) -> Bool { choices.contains(Choice(isDismissed: isDismissed, id: id)) }
}

/// 서버에 닿는지. 끄면 `ScriptedRepository.serverFolderIds`가 nil이다(받아 둔 목록만 있다).
actor FolderListServer {
    private(set) var isOn = true
    func set(_ on: Bool) { isOn = on }
}

/// 폴더 목록을 몇 번째로 읽는지, 사진을 몇 번째로 바꾸는지에 따라 늦게 끝나거나 실패한다.
/// 늦게 돌려주는 값은 부른 순간의 것이라, 그 뒤에 만든 폴더가 들어 있지 않다.
struct ScriptedRepository: PhotoRepository {
    enum Step {
        case normal, wait, fail, waitThenFail
        /// 바꾸기는 저장됐는데 응답을 받지 못한다. 읽기에서는 `fail`과 같다.
        case succeedThenFail
        /// 서버가 답하고 아무것도 하지 않았다(503 `environment_unverified`). 읽기에서는 `fail`과 같다.
        case refuseUnverified
        /// 바꾸기에서만 쓴다. 문이 열릴 때까지 기다린 뒤 거절하거나(`waitThenRefuse`), 저장하고 응답을 받지 못한다.
        /// 읽기에서는 `waitThenFail`과 같다.
        case waitThenRefuse, waitThenSucceedThenFail
    }

    let base: MockPhotoRepository
    let server = FolderListServer()
    /// 사본 묶음 읽기(`copyGroups`)만 실패하게 한다.
    let copyGroupsServer = CopyGroupsServer()
    /// 정해 둔 짝의 다시 추천 안 함, 되돌리기만 실패하게 한다.
    let failingDismissals = FailingDismissals()
    let gate = Gate()
    let reads = Counter()
    let photoReads = Counter()
    /// 전체 사진을 읽은 뒤, 그 값을 돌려주기 전에 부른다. 읽은 값은 이때 바뀐 것을 모른다.
    var onPhotoRead: (@Sendable (_ read: Int) async -> Void)?
    let editGate = Gate()
    let editCalls = Counter()
    /// 휴지통 칸 빼기(`clearTrashedFolder`) 수.
    let clearCalls = Counter()
    /// 처음 이만큼의 칸 빼기는 서버에 닿지 못한다.
    var failingClears = 0
    private let step: @Sendable (_ read: Int) -> Step
    private let editStep: @Sendable (_ edit: Int) -> Step
    let undoCalls = Counter()
    private let undoStep: @Sendable (_ undo: Int) -> Step
    let trashReads = Counter()
    private let trashStep: @Sendable (_ read: Int) -> Step
    let thumbnailReads = Counter()
    /// 큰 썸네일(1600px) 읽기 수.
    let largeThumbnailReads = Counter()
    /// `editedThumbnail`을 거치지 않고 큰 썸네일을 읽은 사진. 사진 화면은 `editedThumbnail`로 읽어, 편집 화면이 연 사진만 남는다.
    let largeThumbnailIds = IdLog()
    @TaskLocal private static var readsEdited = false
    /// 그림을 돌려준 썸네일 읽기 수.
    let thumbnailsReturned = Counter()
    private let thumbnailStep: @Sendable (_ read: Int) -> Step
    /// 내보낼 사진과 원본. 정하지 않으면 `base`의 것이다.
    var exported: (photos: [Photo], originals: TestOriginals)?

    init(
        base: MockPhotoRepository,
        step: @escaping @Sendable (_ read: Int) -> Step = { _ in .normal },
        editStep: @escaping @Sendable (_ edit: Int) -> Step = { _ in .normal },
        undoStep: @escaping @Sendable (_ undo: Int) -> Step = { _ in .normal },
        trashStep: @escaping @Sendable (_ read: Int) -> Step = { _ in .normal },
        thumbnailStep: @escaping @Sendable (_ read: Int) -> Step = { _ in .normal }
    ) {
        self.thumbnailStep = thumbnailStep
        self.trashStep = trashStep
        self.undoStep = undoStep
        self.base = base
        self.editStep = editStep
        self.step = step
    }

    func serverFolderIds() async -> Set<Folder.ID>? {
        guard await server.isOn else { return nil }
        return try? Set(await base.folders().map(\.id))
    }

    func folders() async throws -> [Folder] {
        let folders = try await base.folders()
        switch step(await reads.next()) {
        case .normal: break
        case .wait:
            _ = await gate.enter()
            // 진짜 요청처럼, 기다리는 동안 취소되면 값을 주지 않는다.
            try Task.checkCancellation()
        case .fail, .succeedThenFail, .refuseUnverified: throw URLError(.notConnectedToInternet)
        case .waitThenFail, .waitThenRefuse, .waitThenSucceedThenFail:
            _ = await gate.enter()
            throw URLError(.timedOut)
        }
        return folders
    }

    func inboxFolderId() async throws -> Folder.ID { try await base.inboxFolderId() }
    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder {
        try await base.createFolder(name: name, parentId: parentId)
    }
    /// 사진 바꾸기처럼 `editStep`을 따른다.
    func renameFolder(_ id: Folder.ID, to name: String) async throws -> Folder {
        try await edit { try await base.renameFolder(id, to: name) }
    }
    func setFolderBlogUrl(_ id: Folder.ID, to url: String?, changeId: PhotoChange.ID) async throws -> FolderBlogChange {
        try await edit { try await base.setFolderBlogUrl(id, to: url, changeId: changeId) }
    }
    /// 사진 바꾸기처럼 `editStep`을 따른다.
    func deleteFolder(
        _ id: Folder.ID, mode: FolderDeleteMode, confirmed: FolderCounts, changeId: PhotoChange.ID
    ) async throws -> FolderDeletion {
        try await edit { try await base.deleteFolder(id, mode: mode, confirmed: confirmed, changeId: changeId) }
    }
    func trashedFolders() async throws -> [TrashedFolder] { try await base.trashedFolders() }
    /// 사진 바꾸기처럼 `editStep`을 따른다.
    func restoreTrashedFolder(
        _ id: Folder.ID, confirmed: FolderCounts, changeId: PhotoChange.ID
    ) async throws -> TrashedFolderRestore {
        try await edit { try await base.restoreTrashedFolder(id, confirmed: confirmed, changeId: changeId) }
    }
    func clearTrashedFolder(_ id: Folder.ID) async throws {
        if await clearCalls.next() <= failingClears { throw URLError(.notConnectedToInternet) }
        try await base.clearTrashedFolder(id)
    }
    func allPhotos() async throws -> [Photo] {
        let read = await photoReads.next()
        let photos = try await base.allPhotos()
        await onPhotoRead?(read)
        return photos
    }
    func photos(in folderId: Folder.ID) async throws -> [Photo] { try await base.photos(in: folderId) }
    func photo(id: Photo.ID) async throws -> Photo { try await base.photo(id: id) }
    func memos() async throws -> [Memo] { try await base.memos() }
    func tags() async throws -> [Chaenpics.Tag] { try await base.tags() }
    func photoTags() async throws -> [PhotoTag] { try await base.photoTags() }
    func links() async throws -> [PhotoLink] { try await base.links() }
    func similarGroups() async throws -> [SimilarGroup] { try await base.similarGroups() }
    func similarMembers() async throws -> [SimilarMember] { try await base.similarMembers() }
    func faces() async throws -> [Face] { try await base.faces() }
    func dismissedSuggestions() async throws -> [DismissedSuggestion] { try await base.dismissedSuggestions() }
    func renamePerson(id: Chaenpics.Tag.ID, name: String) async throws -> Chaenpics.Tag {
        try await edit { try await base.renamePerson(id: id, name: name) }
    }
    func createPet(name: String) async throws -> Chaenpics.Tag { try await edit { try await base.createPet(name: name) } }
    func setHidden(_ isHidden: Bool, kind: DismissedSuggestion.Kind, targetIds: Set<String>) async throws {
        try await edit { try await base.setHidden(isHidden, kind: kind, targetIds: targetIds) }
    }
    func dismissedCleanupItems() async throws -> [DismissedCleanupItem] { try await base.dismissedCleanupItems() }
    /// `copyGroupsServer`에 정한 실패가 있으면 그것을 던진다.
    func copyGroups() async throws -> CopyGroups? {
        if let failure = await copyGroupsServer.failure { throw failure }
        return try await base.copyGroups()
    }
    func setDismissed(_ isDismissed: Bool, _ id: DismissedCleanupItem.ID) async throws {
        if await failingDismissals.fails(isDismissed, id) { throw URLError(.notConnectedToInternet) }
        try await edit { try await base.setDismissed(isDismissed, id) }
    }
    func addFaces(_ faces: [DetectedFace], changeId: PhotoChange.ID) async throws -> AddedFaces {
        try await edit { try await base.addFaces(faces, changeId: changeId) }
    }
    func saveSimilarGroups(_ upload: SimilarUpload, changeId: PhotoChange.ID) async throws -> SavedSimilarGroups {
        try await edit { try await base.saveSimilarGroups(upload, changeId: changeId) }
    }
    func saveBlurScores(_ scores: [BlurScore]) async throws -> [BlurScore] {
        try await edit { try await base.saveBlurScores(scores) }
    }
    func editSimilar(_ similarEdit: SimilarEdit, changeId: PhotoChange.ID) async throws -> SimilarChange {
        try await edit { try await base.editSimilar(similarEdit, changeId: changeId) }
    }
    func nameFaces(
        _ faceIds: Set<Face.ID>, as name: PersonName, confirmedCount: Int, changeId: PhotoChange.ID
    ) async throws -> PersonChange {
        try await edit {
            try await base.nameFaces(faceIds, as: name, confirmedCount: confirmedCount, changeId: changeId)
        }
    }
    func unnameFaces(
        _ faceIds: Set<Face.ID>, from tagId: Chaenpics.Tag.ID, confirmedCount: Int, changeId: PhotoChange.ID
    ) async throws -> PersonChange {
        try await edit {
            try await base.unnameFaces(faceIds, from: tagId, confirmedCount: confirmedCount, changeId: changeId)
        }
    }
    func mergePerson(
        id: Chaenpics.Tag.ID, into otherId: Chaenpics.Tag.ID, confirmedCount: Int, changeId: PhotoChange.ID
    ) async throws -> PersonChange {
        try await edit {
            try await base.mergePerson(id: id, into: otherId, confirmedCount: confirmedCount, changeId: changeId)
        }
    }
    func editPhotos(
        _ edits: [Photo.ID: PhotoEdits], confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> PhotoChange {
        try await edit { try await base.editPhotos(edits, confirmedCount: confirmedCount, changeId: changeId) }
    }
    func saveEdit(_ editJson: String?, of photoId: Photo.ID, seen: String?, changeId: PhotoChange.ID) async throws -> PhotoChange {
        try await edit { try await base.saveEdit(editJson, of: photoId, seen: seen, changeId: changeId) }
    }
    func trashPhotos(
        _ photoIds: Set<Photo.ID>, keeping keptGroups: [KeptGroup], confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TrashChange {
        try await edit {
            try await base.trashPhotos(photoIds, keeping: keptGroups, confirmedCount: confirmedCount, changeId: changeId)
        }
    }
    func trashedPhotos() async throws -> [TrashedPhoto] {
        try await run(trashStep(await trashReads.next())) { try await base.trashedPhotos() }
    }
    func restorePhotos(_ photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID) async throws -> TrashChange {
        try await edit { try await base.restorePhotos(photoIds, confirmedCount: confirmedCount, changeId: changeId) }
    }
    func setLiveVideo(
        _ isOn: Bool, of photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TrashChange {
        try await edit { try await base.setLiveVideo(isOn, of: photoIds, confirmedCount: confirmedCount, changeId: changeId) }
    }
    func purgePhotos(_ deletedAtById: [Photo.ID: Date], confirmedCount: Int) async throws -> PurgeResult {
        try await edit { try await base.purgePhotos(deletedAtById, confirmedCount: confirmedCount) }
    }
    func deleteTags(_ confirmed: [TagUse], changeId: PhotoChange.ID) async throws -> TagDeletion {
        try await edit { try await base.deleteTags(confirmed, changeId: changeId) }
    }
    func keepTags(_ tagIds: Set<Chaenpics.Tag.ID>) async throws -> [Chaenpics.Tag] {
        try await edit { try await base.keepTags(tagIds) }
    }
    func createTag(name: String, kind: Chaenpics.Tag.Kind) async throws -> Chaenpics.Tag {
        try await edit { try await base.createTag(name: name, kind: kind) }
    }
    func editTags(
        _ choices: [Chaenpics.Tag.ID: Bool], of photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TagChange {
        try await edit { try await base.editTags(choices, of: photoIds, confirmedCount: confirmedCount, changeId: changeId) }
    }
    func editMemo(_ edit: AttachmentEdit<Memo>, unchangedFrom seen: Memo?, changeId: PhotoChange.ID) async throws -> AttachmentChange<Memo> {
        try await self.edit { try await base.editMemo(edit, unchangedFrom: seen, changeId: changeId) }
    }
    func editLink(_ edit: AttachmentEdit<PhotoLink>, unchangedFrom seen: PhotoLink?, changeId: PhotoChange.ID) async throws -> AttachmentChange<PhotoLink> {
        try await self.edit { try await base.editLink(edit, unchangedFrom: seen, changeId: changeId) }
    }
    private func edit<Change>(_ change: () async throws -> Change) async throws -> Change {
        try await run(editStep(await editCalls.next()), change)
    }
    private func run<Change>(_ step: Step, _ change: () async throws -> Change) async throws -> Change {
        switch step {
        case .normal: break
        case .wait: _ = await editGate.enter()
        case .fail: throw URLError(.notConnectedToInternet)
        case .waitThenFail:
            _ = await editGate.enter()
            throw URLError(.timedOut)
        case .refuseUnverified: throw PhotoRepositoryError.environmentUnverified
        case .succeedThenFail:
            _ = try await change()
            throw URLError(.timedOut)
        case .waitThenRefuse:
            _ = await editGate.enter()
            throw PhotoRepositoryError.environmentUnverified
        case .waitThenSucceedThenFail:
            _ = await editGate.enter()
            _ = try await change()
            throw URLError(.timedOut)
        }
        return try await change()
    }
    func undoChange(id: PhotoChange.ID, confirmedCount: Int?) async throws -> PhotoChange {
        try await run(undoStep(await undoCalls.next())) { try await base.undoChange(id: id, confirmedCount: confirmedCount) }
    }
    func photosToExport(_ photoIds: Set<Photo.ID>) async throws -> [Photo] {
        if let exported { return exported.photos.filter { photoIds.contains($0.id) } }
        return try await base.photosToExport(photoIds)
    }
    func copyOriginal(of photo: Photo, to url: URL) async throws {
        if let exported { return try await exported.originals.copyOriginal(of: photo, to: url) }
        try await base.copyOriginal(of: photo, to: url)
    }
    func copyLiveVideo(of photo: Photo, to url: URL) async throws {
        if let exported { return try await exported.originals.copyLiveVideo(of: photo, to: url) }
        try await base.copyLiveVideo(of: photo, to: url)
    }
    func exportPresets() async throws -> [ExportPreset] { try await base.exportPresets() }
    func saveExportPreset(_ preset: ExportPreset, replacing: Bool) async throws -> ExportPreset {
        try await edit { try await base.saveExportPreset(preset, replacing: replacing) }
    }
    func thumbnail(for photoId: Photo.ID, size: ThumbnailSize) async throws -> UIImage {
        if size == .large {
            _ = await largeThumbnailReads.next()
            if !Self.readsEdited { await largeThumbnailIds.append(photoId) }
        }
        let image = try await run(thumbnailStep(await thumbnailReads.next())) { try await base.thumbnail(for: photoId, size: size) }
        _ = await thumbnailsReturned.next()
        return image
    }

    /// 기본 구현(`PhotoRepository.editedThumbnail`)과 같고, 그 안의 썸네일 읽기를 편집 화면의 것과 가른다.
    func editedThumbnail(for photoId: Photo.ID, editJson: String?, size: ThumbnailSize) async throws -> UIImage {
        let original = try await Self.$readsEdited.withValue(true) { try await thumbnail(for: photoId, size: size) }
        guard case .edited(let edit) = PhotoEdit.read(editJson), edit.changesGeometry else { return original }
        guard let image = edit.rendered(original) else { throw PhotoEditRenderFailed() }
        return image
    }
}

@MainActor
func waitUntil(_ condition: () async -> Bool) async throws {
    for _ in 0..<2_000 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("2초 안에 조건이 맞지 않았다")
}

/// 누른 일이 끝날 때까지 기다린다.
extension NewFolderForm {
    func save(with create: @escaping (_ name: String) async throws -> Void) async -> Bool {
        await startSaving(with: create)?.value ?? false
    }
}

extension MoveForm {
    /// 시트는 넘기고 바로 닫히지만, 시험은 뒤에서 보낸 옮기기가 끝날 때까지 기다린다. 옮겼으면 true.
    func move() async -> Bool { await sent(send()) }
    func moveToRecommended() async -> Bool { await sent(await startMovingToRecommended()?.value == true) }

    private func sent(_ isHandedOver: Bool) async -> Bool {
        guard isHandedOver, let batch else { return false }
        return await batch.sent()
    }
}

extension BatchForm {
    /// `BatchSender`가 이 대상을 다 보낼 때까지 기다린다. 보내지 못했으면 false.
    func sent() async -> Bool {
        let sender = editor.batchSender
        await sender.untilIdle()
        return !sender.failures.contains { $0.form === self }
    }
}

extension PhotoVideos {
    /// 동영상을 틀지 않는 화면 시험에서 쓴다. 누르면 받지 못해 실패한다.
    @MainActor static var unavailable: PhotoVideos {
        PhotoVideos { _ in
            StreamedVideo(
                stream: CopiedOriginalStream(fileExtension: "mov") { _ in throw URLError(.notConnectedToInternet) },
                fileExtension: "mov", mime: "video/quicktime"
            )
        }
    }
}

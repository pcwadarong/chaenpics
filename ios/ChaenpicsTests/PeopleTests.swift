import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

private typealias Tag = Chaenpics.Tag

private let strangerIds: Set<Face.ID> = ["face-a-1", "face-a-2", "face-a-3", "face-a-4"]
private let strangerPhotoIds: Set<Photo.ID> = ["photo-28", "photo-29", "photo-31", "photo-39"]

/// 목데이터의 모든 사진이 올린 지 30일을 넘겨 완전히 지울 수 있는 때.
private let unlockedDay = try! Date("2027-06-01T00:00:00Z", strategy: .iso8601)

private extension MockPhotoRepository {
    func purge(_ ids: Set<Photo.ID>) async throws {
        let deletedAtById = PurgeTarget(photos: try await trashedPhotos().filter { ids.contains($0.id) }).deletedAtById
        _ = try await purgePhotos(deletedAtById, confirmedCount: ids.count)
    }
}

/// 저장소에 있는 것 전부. 바꾸지 말아야 할 것이 바뀌었는지 통째로 비교한다.
private struct Stored: Equatable {
    var photos: [Photo]
    var tags: [Tag.ID: Tag]
    var photoTags: Set<PhotoTag>
    var faces: [Face]
    var hiddenIds: Set<String>

    init(_ repository: any PhotoRepository) async throws {
        photos = try await repository.allPhotos()
        tags = Dictionary(uniqueKeysWithValues: try await repository.tags().map { ($0.id, $0) })
        photoTags = Set(try await repository.photoTags())
        faces = try await repository.faces()
        hiddenIds = Set(try await repository.dismissedSuggestions().map(\.targetId))
    }
}

struct MockPeopleRepositoryTests {
    private let repository: MockPhotoRepository

    init() throws { repository = MockPhotoRepository(library: try .load(), purgeWait: 0, now: { unlockedDay }) }

    @Test("이름을 바꿨을 때, 그 사람의 이름만 바뀌고 사진과 다른 사람은 그대로여야 한다")
    func renamesOnlyOne() async throws {
        var expected = try await Stored(repository)
        _ = try await repository.renamePerson(id: "tag-jimin", name: " 지민 (회사) ")
        expected.tags["tag-jimin"]?.name = "지민 (회사)"
        #expect(try await Stored(repository) == expected)
    }

    @Test("쓸 수 없는 이름이거나 사람이 아닐 때, 이유를 알리고 아무것도 바꾸지 않아야 한다")
    func rejectsRename() async throws {
        let before = try await Stored(repository)
        let mom = try #require(before.tags["tag-mom"])
        let pet = try #require(before.tags["tag-kongi"])
        for name in ["엄마", " 엄마\n", "엄마".decomposedStringWithCanonicalMapping] {
            await #expect(throws: PhotoRepositoryError.tagNameTaken(mom)) {
                try await repository.renamePerson(id: "tag-jimin", name: name)
            }
        }
        await #expect(throws: PhotoRepositoryError.tagNameTaken(pet)) { try await repository.createPet(name: "콩이") }
        await #expect(throws: PhotoRepositoryError.tagNameEmpty) { try await repository.renamePerson(id: "tag-jimin", name: " ") }
        await #expect(throws: PhotoRepositoryError.tagNameTooLong) {
            try await repository.renamePerson(id: "tag-jimin", name: String(repeating: "가", count: 101))
        }
        await #expect(throws: PhotoRepositoryError.tagNotFound(["tag-sea"])) { try await repository.renamePerson(id: "tag-sea", name: "강") }
        #expect(try await Stored(repository) == before)
    }

    @Test("종류가 다른 태그와 이름이 같을 때, 막지 않아야 한다")
    func allowsSameNameAcrossKinds() async throws {
        #expect(try await repository.createPet(name: "엄마").kind == .pet)
        #expect(try await repository.createPet(name: "하늘").kind == .pet)
        #expect(try await repository.renamePerson(id: "tag-jimin", name: "콩이").kind == .person)
    }

    @Test("이름에 번호를 붙일 때, 아직 쓰지 않는 다음 번호여야 한다")
    func numbersName() {
        func person(_ name: String, _ kind: Tag.Kind = .person) -> Tag { Tag(id: name, kind: kind, name: name, status: .fixed) }
        let tags = [person("이나무"), person("이나무(2)"), person("민수"), person("민수(2)", .pet), person("3반 (회사)")]
        #expect(tags.numberedPersonName(from: " 이나무 ", kind: .person) == "이나무(3)")
        #expect(tags.numberedPersonName(from: "이나무(2)", kind: .person) == "이나무(3)")
        #expect(tags.numberedPersonName(from: "민수", kind: .person) == "민수(2)")
        #expect(tags.numberedPersonName(from: "3반 (회사)", kind: .person) == "3반 (회사)(2)")
        // 이름을 바꾸는 본인이 쓰던 번호는 그대로 쓸 수 있다.
        #expect(tags.numberedPersonName(from: "이나무", kind: .person, excluding: "이나무(2)") == "이나무(2)")
    }

    @Test("숨겼다가 다시 보이게 했을 때, 고른 것만 숨고 사진과 태그, 얼굴은 바뀌지 않아야 한다")
    func hidesOnlyTarget() async throws {
        let before = try await Stored(repository)
        for _ in 0..<2 { try await repository.setHidden(true, kind: .hiddenPerson, targetIds: ["tag-jimin"]) }
        try await repository.setHidden(true, kind: .hiddenFace, targetIds: ["face-c-1"])
        #expect(try await repository.dismissedSuggestions().count == 2)
        var expected = before
        expected.hiddenIds = ["tag-jimin", "face-c-1"]
        #expect(try await Stored(repository) == expected)

        try await repository.setHidden(false, kind: .hiddenPerson, targetIds: ["tag-jimin"])
        expected.hiddenIds = ["face-c-1"]
        #expect(try await Stored(repository) == expected)
        await #expect(throws: PhotoRepositoryError.facesChanged) {
            try await repository.setHidden(true, kind: .hiddenFace, targetIds: ["face-mom-1"])
        }
    }

    @Test("새 이름을 붙였다가 되돌렸을 때, 그 얼굴의 사진에만 태그가 붙고 되돌리면 이름까지 처음으로 돌아가야 한다")
    func namesAndUndoes() async throws {
        let before = try await Stored(repository)
        let change = try await repository.nameFaces(strangerIds, as: .new(" 민수 "), confirmedCount: 4, changeId: "c1")
        var expected = before
        expected.tags[change.tag.id] = Tag(id: change.tag.id, kind: .person, name: "민수", status: .fixed)
        expected.photoTags.formUnion(strangerPhotoIds.map { PhotoTag(photoId: $0, tagId: change.tag.id) })
        for index in expected.faces.indices where strangerIds.contains(expected.faces[index].id) {
            expected.faces[index].tagId = change.tag.id
        }
        #expect(try await Stored(repository) == expected)
        #expect(change.photoIds == strangerPhotoIds)

        // 응답을 받지 못해 다시 보낸 요청은 두 번 저장되지 않는다.
        #expect(try await repository.nameFaces(strangerIds, as: .new(" 민수 "), confirmedCount: 4, changeId: "c1") == change)
        await #expect(throws: PhotoRepositoryError.changeIdReused) {
            try await repository.nameFaces(strangerIds, as: .new("영희"), confirmedCount: 4, changeId: "c1")
        }
        #expect(try await Stored(repository) == expected)

        await #expect(throws: PhotoRepositoryError.confirmationRequired(targetCount: 4)) {
            try await repository.undoChange(id: "c1", confirmedCount: nil)
        }
        _ = try await repository.undoChange(id: "c1", confirmedCount: 4)
        #expect(try await Stored(repository) == before)
    }

    @Test("있는 사람에게 더했다가 되돌렸을 때, 원래 붙어 있던 태그와 그 사람은 남아야 한다")
    func undoKeepsExistingPerson() async throws {
        let before = try await Stored(repository)
        let change = try await repository.nameFaces(strangerIds, as: .existing("tag-mom"), confirmedCount: 4, changeId: "c1")
        // photo-28과 photo-39에는 엄마가 이미 붙어 있다.
        #expect(change.photoIds == ["photo-29", "photo-31"])
        #expect(try await Stored(repository).tags == before.tags)
        _ = try await repository.undoChange(id: "c1", confirmedCount: 2)
        #expect(try await Stored(repository) == before)
    }

    @Test("새로 만든 이름을 다른 사진에도 붙였을 때, 되돌려도 그 사진의 태그와 이름은 남아야 한다")
    func undoKeepsNameInUse() async throws {
        let change = try await repository.nameFaces(strangerIds, as: .new("민수"), confirmedCount: 4, changeId: "c1")
        _ = try await repository.editTags([change.tag.id: true], of: ["photo-01"], confirmedCount: nil)
        _ = try await repository.undoChange(id: "c1", confirmedCount: 4)
        let after = try await Stored(repository)
        #expect(after.tags[change.tag.id]?.name == "민수")
        #expect(after.photoTags.filter { $0.tagId == change.tag.id } == [PhotoTag(photoId: "photo-01", tagId: change.tag.id)])
    }

    @Test("그 뒤에 한 장에서 태그를 뗐을 때, 어떤 사진인지 알리고 하나도 되돌리지 않아야 한다")
    func undoRefusesLaterChange() async throws {
        let change = try await repository.nameFaces(strangerIds, as: .new("민수"), confirmedCount: 4, changeId: "c1")
        _ = try await repository.editTags([change.tag.id: false], of: ["photo-29"], confirmedCount: nil)
        let before = try await Stored(repository)
        await #expect(throws: PhotoRepositoryError.changedLater(["photo-29"])) {
            try await repository.undoChange(id: "c1", confirmedCount: 4)
        }
        #expect(try await Stored(repository) == before)
    }

    @Test("같은 이름이 있거나, 장 수나 얼굴이 확인한 것과 다르거나, 지우는 중인 사진이 있을 때, 아무것도 바꾸지 않아야 한다")
    func rejectsNaming() async throws {
        await repository.startPurging(["photo-55"])
        let before = try await Stored(repository)
        let mom = try #require(before.tags["tag-mom"])
        func expectError(_ error: PhotoRepositoryError, _ ids: Set<Face.ID>, _ name: PersonName, _ count: Int) async {
            await #expect(throws: error) {
                try await repository.nameFaces(ids, as: name, confirmedCount: count, changeId: UUID().uuidString)
            }
        }
        await expectError(.tagNameTaken(mom), strangerIds, .new("엄마"), 4)
        await expectError(.confirmationRequired(targetCount: 4), strangerIds, .new("민수"), 3)
        await expectError(.facesChanged, ["face-a-1", "face-mom-1"], .new("민수"), 1)
        await expectError(.facesChanged, ["face-a-1", "없는 얼굴"], .new("민수"), 1)
        await expectError(.tagNotFound(["tag-sea"]), strangerIds, .existing("tag-sea"), 4)
        await expectError(.photoPurging(["photo-55"]), ["face-b-1", "face-b-2"], .new("민수"), 2)
        #expect(try await Stored(repository) == before)
    }

    @Test("사진을 완전히 지웠을 때, 그 사진의 얼굴과 숨긴 기록만 없어지고 다른 얼굴과 이름은 그대로여야 한다")
    func purgeRemovesFaces() async throws {
        try await repository.setHidden(true, kind: .hiddenFace, targetIds: ["face-a-1", "face-a-2"])
        // photo-28에는 엄마의 얼굴과 모르는 얼굴이 함께 있다.
        _ = try await repository.trashPhotos(["photo-28"], confirmedCount: 1, changeId: "t1")
        var expected = try await Stored(repository)
        try await repository.purge(["photo-28"])
        expected.faces.removeAll { $0.photoId == "photo-28" }
        expected.photoTags = expected.photoTags.filter { $0.photoId != "photo-28" }
        expected.hiddenIds = ["face-a-2"]
        #expect(try await Stored(repository) == expected)
    }
}

/// 지민을 엄마에게 합친다. 지민의 사진은 세 장이고, 그중 photo-28에는 엄마도 있다.
struct MergePersonTests {
    private let repository: MockPhotoRepository
    private let jiminPhotoIds: Set<Photo.ID> = ["photo-24", "photo-28", "photo-60"]

    init() async throws {
        var library = try MockLibrary.load()
        library.photoTags.append(PhotoTag(photoId: "photo-28", tagId: "tag-jimin"))
        // 휴지통에 있는 사진도 옮기지 않으면, 복구했을 때 사람이 없는 사진이 된다.
        let index = try #require(library.photos.firstIndex { $0.id == "photo-60" })
        library.photos[index].deletedAt = .now
        repository = MockPhotoRepository(library: library, purgeWait: 0, now: { unlockedDay })
    }

    private func merge(
        _ id: Tag.ID = "tag-jimin", into otherId: Tag.ID = "tag-mom", count: Int = 3, changeId: String = "m1"
    ) async throws -> PersonChange {
        try await repository.mergePerson(id: id, into: otherId, confirmedCount: count, changeId: changeId)
    }

    @Test("합쳤다가 되돌렸을 때, 지민의 사진과 얼굴만 옮겨 가고 되돌리면 둘 다 나온 사진까지 처음과 같아야 한다", arguments: [false, true])
    func mergesAndUndoes(isHidden: Bool) async throws {
        if isHidden { try await repository.setHidden(true, kind: .hiddenPerson, targetIds: ["tag-jimin"]) }
        let before = try await Stored(repository)
        let change = try await merge()
        var expected = before
        expected.tags["tag-jimin"] = nil
        expected.hiddenIds = []
        expected.photoTags = Set(before.photoTags.map {
            $0.tagId == "tag-jimin" ? PhotoTag(photoId: $0.photoId, tagId: "tag-mom") : $0
        })
        for index in expected.faces.indices where expected.faces[index].tagId == "tag-jimin" {
            expected.faces[index].tagId = "tag-mom"
        }
        #expect(try await Stored(repository) == expected)
        #expect(change.photoIds == jiminPhotoIds && change.merged == before.tags["tag-jimin"])

        // 응답을 받지 못해 다시 보낸 요청은 한 번만 저장된다.
        #expect(try await merge() == change)
        await #expect(throws: PhotoRepositoryError.changeIdReused) { try await merge("tag-mom", into: "tag-jimin") }
        #expect(try await Stored(repository) == expected)

        await #expect(throws: PhotoRepositoryError.confirmationRequired(targetCount: 3)) {
            try await repository.undoChange(id: "m1", confirmedCount: 2)
        }
        _ = try await repository.undoChange(id: "m1", confirmedCount: 3)
        #expect(try await Stored(repository) == before)
    }

    @Test("합친 뒤에 남은 사람의 다른 사진과 이름을 바꿨을 때, 되돌려도 그 변경은 남아야 한다")
    func undoKeepsLaterEdits() async throws {
        var expected = try await Stored(repository)
        _ = try await merge()
        _ = try await repository.editTags(["tag-mom": true], of: ["photo-01"], confirmedCount: nil)
        _ = try await repository.renamePerson(id: "tag-mom", name: "어머니")
        _ = try await repository.undoChange(id: "m1", confirmedCount: 3)
        expected.photoTags.insert(PhotoTag(photoId: "photo-01", tagId: "tag-mom"))
        expected.tags["tag-mom"]?.name = "어머니"
        #expect(try await Stored(repository) == expected)
    }

    @Test("사진이 없는 사람을 합쳤다가 되돌렸을 때, 이름만 없어졌다가 돌아와야 한다")
    func mergesWithoutPhotos() async throws {
        let pet = try await repository.createPet(name: "보리")
        let before = try await Stored(repository)
        _ = try await merge(pet.id, into: "tag-kongi", count: 0)
        #expect(try await Stored(repository).tags[pet.id] == nil)
        _ = try await repository.undoChange(id: "m1", confirmedCount: 0)
        #expect(try await Stored(repository) == before)
    }

    @Test("장 수가 다르거나, 종류가 다르거나, 지우는 중인 사진이 있을 때, 아무것도 합치지 않아야 한다")
    func rejectsMerge() async throws {
        let before = try await Stored(repository)
        await #expect(throws: PhotoRepositoryError.confirmationRequired(targetCount: 3)) { try await merge(count: 2) }
        await #expect(throws: PhotoRepositoryError.invalidRequest) { try await merge(into: "tag-kongi") }
        await #expect(throws: PhotoRepositoryError.invalidRequest) { try await merge(into: "tag-jimin") }
        await #expect(throws: PhotoRepositoryError.tagNotFound(["tag-sea"])) { try await merge(into: "tag-sea") }
        await repository.startPurging(["photo-60"])
        await #expect(throws: PhotoRepositoryError.photoPurging(["photo-60"])) { try await merge() }
        #expect(try await Stored(repository) == before)
    }

    @Test("합친 뒤에 사진의 태그를 바꿨거나 없어진 이름을 다시 썼을 때, 하나도 되돌리지 않아야 한다")
    func undoRefusesConflict() async throws {
        _ = try await merge()
        let reused = try await repository.nameFaces(["face-c-1"], as: .new("지민"), confirmedCount: 1, changeId: "c1").tag
        var before = try await Stored(repository)
        await #expect(throws: PhotoRepositoryError.tagNameTaken(reused)) {
            try await repository.undoChange(id: "m1", confirmedCount: 3)
        }
        #expect(try await Stored(repository) == before)

        _ = try await repository.editTags(["tag-mom": false], of: ["photo-24"], confirmedCount: nil)
        before = try await Stored(repository)
        await #expect(throws: PhotoRepositoryError.changedLater(["photo-24"])) {
            try await repository.undoChange(id: "m1", confirmedCount: 3)
        }
        #expect(try await Stored(repository) == before)
    }

    @Test("합친 뒤에 그 사진을 옮기고 버리고 메모를 썼을 때, 각각 따로 되돌아가고 모두 되돌리면 처음과 같아야 한다", arguments: [
        ["m1", "move", "trash", "memo", "day"], ["day", "memo", "trash", "move", "m1"], ["trash", "m1", "memo", "day", "move"],
    ])
    func undoesWithOtherChanges(order: [PhotoChange.ID]) async throws {
        let before = try await Stored(repository)
        let memos = try await repository.memos().count
        _ = try await merge()
        _ = try await repository.editPhotos(
            ["photo-24": PhotoEdits(folderId: "folder-inbox")], confirmedCount: nil, changeId: "move"
        )
        _ = try await repository.trashPhotos(["photo-24", "photo-28"], confirmedCount: 2, changeId: "trash")
        _ = try await repository.editMemo(.add(.photo("photo-24"), "메모"), changeId: "memo")
        _ = try await repository.editMemo(.add(.day("2026-11-15"), "하루"), changeId: "day")
        let counts = ["m1": 3, "trash": 2]
        for id in order { _ = try await repository.undoChange(id: id, confirmedCount: counts[id]) }
        #expect(try await Stored(repository) == before)
        #expect(try await repository.memos().count == memos)
    }

    @Test("여러 장 바꾸기에 쓴 변경 번호로 합치거나 그 반대일 때, 거절하고 먼저 한 것을 되돌릴 수 있어야 한다")
    func refusesReusedChangeId() async throws {
        let before = try await Stored(repository)
        _ = try await repository.trashPhotos(["photo-24"], confirmedCount: 1, changeId: "m1")
        await #expect(throws: PhotoRepositoryError.changeIdReused) { try await merge() }
        _ = try await repository.undoChange(id: "m1", confirmedCount: 1)
        #expect(try await Stored(repository) == before)

        _ = try await merge(changeId: "m2")
        await #expect(throws: PhotoRepositoryError.changeIdReused) {
            try await repository.trashPhotos(["photo-24"], confirmedCount: 1, changeId: "m2")
        }
        _ = try await repository.undoChange(id: "m2", confirmedCount: 3)
        #expect(try await Stored(repository) == before)
    }

    @Test("합친 사진 하나를 완전히 지웠을 때, 그 사진을 알리고 하나도 되돌리지 않아야 한다")
    func purgedPhotoStopsUndo() async throws {
        _ = try await merge()
        try await repository.purge(["photo-60"])
        let before = try await Stored(repository)
        await #expect(throws: PhotoRepositoryError.changedLater(["photo-60"])) {
            try await repository.undoChange(id: "m1", confirmedCount: 3)
        }
        #expect(try await Stored(repository) == before)
    }

    @Test("합쳐서 없어진 사람을 다시 붙이게 되는 되돌리기는, 하지 않아야 한다")
    func olderUndoKeepsPersonGone() async throws {
        let removal = try await repository.editTags(["tag-jimin": false], of: ["photo-24"], confirmedCount: nil)
        _ = try await merge(count: 2)
        let before = try await Stored(repository)
        await #expect(throws: PhotoRepositoryError.changedLater(["photo-24"])) {
            try await repository.undoChange(id: try #require(removal.id), confirmedCount: nil)
        }
        #expect(try await Stored(repository) == before)
    }
}

@MainActor
struct PeopleModelTests {
    private let base: MockPhotoRepository

    init() throws { base = MockPhotoRepository(library: try .load(), purgeWait: 0) }

    private func loaded(_ repository: any PhotoRepository) async throws -> (PeopleModel, People) {
        let (model, _, people) = try await loadedWithEditor(repository)
        return (model, people)
    }

    private func loadedWithEditor(_ repository: any PhotoRepository) async throws -> (PeopleModel, PhotoEditor, People) {
        let editor = PhotoEditor(repository: repository)
        let model = PeopleModel(repository: repository, editor: editor)
        await model.loader.load()
        return (model, editor, try #require(model.loader.value))
    }

    /// 화면에 있는 값이 저장소에서 새로 읽은 값과 같은지.
    private func expectMatchesStored(_ model: PeopleModel, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let shown = try #require(model.loader.value)
        let (_, stored) = try await loaded(base)
        #expect(shown.persons == stored.persons, sourceLocation: sourceLocation)
        #expect(shown.pets == stored.pets, sourceLocation: sourceLocation)
        #expect(shown.hiddenPeople == stored.hiddenPeople, sourceLocation: sourceLocation)
        #expect(shown.unknownFaces == stored.unknownFaces, sourceLocation: sourceLocation)
        #expect(shown.hiddenFaces == stored.hiddenFaces, sourceLocation: sourceLocation)
        #expect(Set(shown.tags) == Set(stored.tags), sourceLocation: sourceLocation)
    }

    @Test("목데이터를 읽었을 때, 사진이 많은 사람부터 나오고 모르는 얼굴은 같은 사람끼리 묶여야 한다")
    func summarizes() async throws {
        let (_, people) = try await loaded(base)
        #expect(people.persons.map(\.tag.name) == ["엄마", "지민"] && people.persons.map(\.photoCount) == [7, 2])
        #expect(people.pets.map(\.tag.name) == ["콩이"] && people.pets.map(\.photoCount) == [14])
        #expect(people.unknownFaces.map(\.photoIds.count) == [4, 2, 1])
        #expect(people.photos(of: "tag-jimin").map(\.id) == ["photo-24", "photo-60"])
    }

    @Test("이름을 붙이고, 바꾸고, 숨기고, 되돌렸을 때, 다시 읽지 않은 화면도 저장된 값과 같아야 한다")
    func staysInSync() async throws {
        let (model, editor, people) = try await loadedWithEditor(base)
        try await model.save(.face(people.unknownFaces[0]), as: .new("민수"), confirmedCount: 4, changeId: "c1")
        try await expectMatchesStored(model)
        let change = try #require(editor.personChanges.last)
        try await model.save(.person(change.tag), as: .new("민수 (회사)"), confirmedCount: 4, changeId: "c2")
        #expect(model.currentName(of: change.tag) == "민수 (회사)")
        try await model.setHidden(true, person: change.tag.id)
        try await model.setHidden(true, person: "tag-kongi")
        try await model.setHidden(true, face: people.unknownFaces[1])
        try await model.save(.newPet, as: .new("보리"), confirmedCount: 0, changeId: "c3")
        try await expectMatchesStored(model)
        #expect(model.loader.value?.photos(of: "tag-kongi").count == 14)

        try await model.undo(change)
        #expect(editor.personChanges.isEmpty && model.loader.value?.person(change.tag.id) == nil)
        try await expectMatchesStored(model)
        try await model.setHidden(false, person: "tag-kongi")
        try await model.setHidden(false, face: people.unknownFaces[1])
        try await expectMatchesStored(model)
    }

    @Test("숨긴 사람을 합친 응답과 되돌린 응답을 받지 못했을 때, 다시 눌러도 한 번만 바뀌고 둘 다 나온 사진까지 돌아와야 한다")
    func retriesMerge() async throws {
        _ = try await base.editTags(["tag-jimin": true], of: ["photo-28"], confirmedCount: nil)
        try await base.setHidden(true, kind: .hiddenPerson, targetIds: ["tag-jimin"])
        let before = try await Stored(base)
        let repository = ScriptedRepository(
            base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal }, undoStep: { $0 == 1 ? .succeedThenFail : .normal }
        )
        let (model, editor, people) = try await loadedWithEditor(repository)
        let form = NamingForm(subject: .person(try #require(people.person("tag-jimin")).tag), name: "엄마")
        #expect(form.submit(among: people.tags) == nil)
        form.confirmSamePerson()
        let store: NamingForm.Store = { try await model.save(form.subject, as: $0, confirmedCount: 3, changeId: $1) }
        #expect(await !form.save(.existing("tag-mom"), with: store))
        #expect(form.saving.errorMessage != nil && form.step == .confirming(.existing("tag-mom")))
        #expect(await form.save(.existing("tag-mom"), with: store))
        #expect(model.loader.value?.person("tag-jimin") == nil && model.loader.value?.person("tag-mom")?.photoCount == 9)
        try await expectMatchesStored(model)

        let change = try #require(editor.personChanges.last)
        await #expect(throws: URLError.self) { try await model.undo(change) }
        try await model.undo(change)
        #expect(try await Stored(base) == before)
        try await expectMatchesStored(model)
    }

    @Test("이름이 붙은 얼굴의 사람을 다시 합쳤을 때, 마지막 것부터 차례로 되돌려야 한다")
    func undoesInOrder() async throws {
        let before = try await Stored(base)
        let (model, editor, people) = try await loadedWithEditor(base)
        try await model.save(.face(people.unknownFaces[0]), as: .new("민수"), confirmedCount: 4, changeId: "c1")
        let minsu = try #require(editor.personChanges.last).tag
        try await model.save(.person(minsu), as: .existing("tag-mom"), confirmedCount: 4, changeId: "c2")
        try await expectMatchesStored(model)
        while let change = editor.personChanges.last {
            try await model.undo(change)
            try await expectMatchesStored(model)
        }
        #expect(try await Stored(base) == before)
    }

    @Test("확인하는 사이에 얼굴에 다른 이름이 붙었을 때, 저장하지 않고 다시 확인하게 해야 한다")
    func refusesOutdatedFace() async throws {
        let (model, people) = try await loaded(base)
        let form = NamingForm(subject: .face(people.unknownFaces[0]), name: "민수")
        _ = form.submit(among: people.tags)
        _ = try await base.nameFaces(["face-a-1"], as: .existing("tag-mom"), confirmedCount: 1, changeId: "other")
        let before = try await Stored(base)
        #expect(await !form.save(.new("민수")) { try await model.save(form.subject, as: $0, confirmedCount: 4, changeId: $1) })
        #expect(form.step == .outdated)
        #expect(try await Stored(base) == before)
    }

    @Test("시트를 연 뒤에 같은 이름이 생겼을 때, 합치지 않고 그 사람인지 물어야 한다")
    func asksAboutLateName() async throws {
        let (model, people) = try await loaded(base)
        let form = NamingForm(subject: .newPet, name: "보리")
        let name = try #require(form.submit(among: people.tags))
        let bori = try await base.createPet(name: "보리")
        #expect(await !form.save(name) { try await model.save(form.subject, as: $0, confirmedCount: 0, changeId: $1) })
        #expect(form.step == .asking(bori))
        #expect(model.loader.value?.person(bori.id) != nil)
    }
}

/// 저장하지 못한 태그가 있을 때의 이름 붙이기, 합치기와 되돌리기.
/// 지민은 photo-24에, 엄마는 photo-30에 있고 photo-01에는 둘 다 없다.
@MainActor
struct UnsavedPersonTagTests {
    private let base: MockPhotoRepository
    private let jimin: Tag

    init() async throws {
        var library = try MockLibrary.load()
        library.tags.append(Tag(id: "tag-dad", kind: .person, name: "아빠", status: .fixed))
        library.photoTags.append(PhotoTag(photoId: "photo-30", tagId: "tag-dad"))
        base = MockPhotoRepository(library: library, purgeWait: 0, now: { unlockedDay })
        jimin = try #require(library.tags.first { $0.id == "tag-jimin" })
    }

    /// `choices`를 한 번에 저장하다 실패한 뒤의 화면. 첫 번째가 실패한 저장이고, 그 뒤는 `failedEdits`에 든 번호만 실패한다.
    private func failed(
        _ choices: [Tag.ID: Bool], of photoId: Photo.ID, failedEdits: Set<Int> = []
    ) async throws -> (PeopleModel, PhotoEditor) {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 || failedEdits.contains($0) ? .fail : .normal })
        let editor = PhotoEditor(repository: repository)
        let model = PeopleModel(repository: repository, editor: editor)
        await model.loader.load()
        for (tagId, isOn) in choices { editor.setTag(tagId, isOn: isOn, for: photoId) }
        try await waitUntil { editor.failedTagPhotoIds == [photoId] }
        return (model, editor)
    }

    /// 화면에 보이는 장 수로 합치고, 태그를 저장해 장 수가 달라졌으면 새 장 수로 다시 합친다.
    private func merge(_ model: PeopleModel, _ id: Tag.ID = "tag-jimin", into otherId: Tag.ID = "tag-mom") async throws {
        let people = try #require(model.loader.value)
        let subject = NamingSubject.person(try #require(people.person(id)).tag)
        do {
            try await model.save(
                subject, as: .existing(otherId), confirmedCount: people.taggedCount(of: id).all, changeId: "merge-\(id)"
            )
        } catch let error as PersonCountChangedError {
            #expect(model.loader.value?.taggedCount(of: id).all == error.count)
            try await model.save(subject, as: .existing(otherId), confirmedCount: error.count, changeId: "merge-\(id)")
        }
    }

    private func tagIds(of photoId: Photo.ID) async throws -> Set<Tag.ID> {
        Set(try await base.photoTags().filter { $0.photoId == photoId }.map(\.tagId))
    }

    private func expectNothingUnsaved(_ editor: PhotoEditor, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(editor.unsavedTags.isEmpty && editor.failedTagPhotoIds.isEmpty, sourceLocation: sourceLocation)
    }

    @Test("저장하지 못한 사람을 합쳤을 때, 태그를 먼저 저장하고 달라진 장 수를 확인받은 뒤에 합치고 되돌리면 고른 대로 남아야 한다", arguments: [
        (photoId: "photo-01", isOn: true, count: 3), (photoId: "photo-24", isOn: false, count: 1),
    ])
    func savesBeforeMerge(photoId: Photo.ID, isOn: Bool, count: Int) async throws {
        var expected = try await Stored(base)
        let (model, editor) = try await failed(["tag-jimin": isOn], of: photoId)
        let error = await #expect(throws: PersonCountChangedError.self) {
            try await model.save(.person(jimin), as: .existing("tag-mom"), confirmedCount: 2, changeId: "m1")
        }
        #expect(error?.count == count)
        let photoTag = PhotoTag(photoId: photoId, tagId: "tag-jimin")
        if isOn { expected.photoTags.insert(photoTag) } else { expected.photoTags.remove(photoTag) }
        #expect(try await Stored(base) == expected)

        try await model.save(.person(jimin), as: .existing("tag-mom"), confirmedCount: count, changeId: "m1")
        #expect(try await tagIds(of: photoId).contains("tag-mom") == isOn)
        try await model.undo(try #require(editor.personChanges.last))
        #expect(try await Stored(base) == expected)
        expectNothingUnsaved(editor)
    }

    @Test("엄마를 떼지 못한 사진의 얼굴에 이름을 붙이고 합친 뒤 모두 되돌렸을 때, 엄마만 떼어져 있어야 한다")
    func namesMergesAndUndoesBoth() async throws {
        var expected = try await Stored(base)
        expected.photoTags.remove(PhotoTag(photoId: "photo-28", tagId: "tag-mom"))
        let (model, editor) = try await failed(["tag-mom": false], of: "photo-28")
        let face = try #require(model.loader.value?.unknownFaces.first { $0.photoIds.contains("photo-28") })
        try await model.save(.face(face), as: .existing("tag-jimin"), confirmedCount: face.photoIds.count, changeId: "c1")
        try await merge(model)
        while let change = editor.personChanges.last { try await model.undo(change) }
        #expect(try await Stored(base) == expected)
        expectNothingUnsaved(editor)
    }

    @Test("아빠를 떼지 못한 채로 두 번 이어 합치고 모두 되돌렸을 때, 아빠만 떼어져 있어야 한다")
    func mergesTwiceAndUndoesBoth() async throws {
        var expected = try await Stored(base)
        expected.photoTags.remove(PhotoTag(photoId: "photo-30", tagId: "tag-dad"))
        let (model, editor) = try await failed(["tag-dad": false], of: "photo-30")
        try await merge(model, "tag-mom", into: "tag-jimin")
        try await merge(model, "tag-jimin", into: "tag-dad")
        while let change = editor.personChanges.last { try await model.undo(change) }
        #expect(try await Stored(base) == expected)
        expectNothingUnsaved(editor)
    }

    @Test("태그를 다시 저장하지 못했을 때, 이름을 붙이거나 합치지 않고 이유를 알리며 쓴 것으로 다시 저장할 수 있어야 한다", arguments: [false, true])
    func stopsWhenTagsFail(isMerge: Bool) async throws {
        let before = try await Stored(base)
        let (model, editor) = try await failed(["tag-sea": true], of: "photo-01", failedEdits: [2])
        let people = try #require(model.loader.value)
        let form = NamingForm(subject: isMerge ? .person(jimin) : .face(people.unknownFaces[0]), name: "엄마")
        _ = form.submit(among: people.tags)
        form.confirmSamePerson()
        let store: NamingForm.Store = {
            try await model.save(form.subject, as: $0, confirmedCount: isMerge ? 2 : 4, changeId: $1)
        }
        #expect(await !form.save(.existing("tag-mom"), with: store))
        #expect(form.saving.errorMessage?.contains("저장하지 못한 태그") == true)
        #expect(form.step == .confirming(.existing("tag-mom")) && form.name == "엄마" && editor.personChanges.isEmpty)
        #expect(editor.unsavedTags == ["photo-01": ["tag-sea": true]])
        #expect(try await Stored(base) == before)

        #expect(await form.save(.existing("tag-mom"), with: store))
        #expect(try await tagIds(of: "photo-01").contains("tag-sea") && editor.personChanges.count == 1)
        expectNothingUnsaved(editor)
    }

    @Test("되돌리기 전에 태그를 저장하지 못했을 때, 되돌리지 않고 이유를 알리며 다시 누르면 태그를 저장하고 되돌려야 한다")
    func undoSavesTagsFirst() async throws {
        var expected = try await Stored(base)
        // 민수를 photo-01에 붙이기가 4번, 되돌리기 전의 저장이 5번이다.
        let (model, editor) = try await failed(["tag-sea": true], of: "photo-01", failedEdits: [4, 5])
        let face = try #require(model.loader.value?.unknownFaces.first)
        try await model.save(.face(face), as: .new("민수"), confirmedCount: 4, changeId: "c1")
        let change = try #require(editor.personChanges.last)
        editor.setTag(change.tag.id, isOn: true, for: "photo-01")
        try await waitUntil { !editor.failedTagPhotoIds.isEmpty }
        let named = try await Stored(base)

        let form = UndoForm(laterChange: "태그를 바꾼")
        #expect(await !form.undo(with: { try await model.undo(change) }, fileName: { _ in nil }))
        #expect(form.errorMessage?.contains("저장하지 못한 태그") == true && form.canUndo)
        #expect(try await Stored(base) == named && editor.personChanges.count == 1)

        #expect(await form.undo(with: { try await model.undo(change) }, fileName: { _ in nil }))
        // 민수를 직접 붙인 사진이 있어 이름은 남는다.
        expected.tags[change.tag.id] = change.tag
        expected.photoTags.formUnion(["tag-sea", change.tag.id].map { PhotoTag(photoId: "photo-01", tagId: $0) })
        #expect(try await Stored(base) == expected)
        expectNothingUnsaved(editor)
    }

    @Test("태그를 저장하는 도중에 합쳤을 때, 그 저장과 이어 고른 태그까지 끝난 뒤에 장 수를 다시 확인해야 한다", .timeLimit(.minutes(1)))
    func waitsForSaving() async throws {
        let before = try await tagIds(of: "photo-01")
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .wait : .normal })
        let editor = PhotoEditor(repository: repository)
        let model = PeopleModel(repository: repository, editor: editor)
        await model.loader.load()
        editor.setTag("tag-jimin", isOn: true, for: "photo-01")
        await repository.editGate.waitForCalls(1)
        editor.setTag("tag-sea", isOn: true, for: "photo-01")
        let merging = Task { try await merge(model) }
        try await Task.sleep(for: .milliseconds(20))
        #expect(await repository.editCalls.count == 1)
        await repository.editGate.open(1)
        try await merging.value
        #expect(try await tagIds(of: "photo-01") == before.union(["tag-mom", "tag-sea"]))
        expectNothingUnsaved(editor)
    }

    @Test("태그와 즐겨찾기를 저장하지 못한 사진을 완전히 지웠을 때, 고른 값을 버리고 알리며 합치기를 막지 않아야 한다")
    func dropsChoicesOfPurgedPhoto() async throws {
        let (model, editor) = try await failed(["tag-jimin": true, "tag-sea": true], of: "photo-01", failedEdits: [2])
        editor.setFavorite(true, for: "photo-01")
        try await waitUntil { editor.failedFavoriteIds == ["photo-01"] }
        _ = try await base.trashPhotos(["photo-01"], confirmedCount: 1, changeId: "t1")
        try await base.purge(["photo-01"])
        try await merge(model)
        #expect(editor.purgedTagPhotoIds == ["photo-01"] && editor.personChanges.count == 1)
        expectNothingUnsaved(editor)
        editor.retryFavorites()
        try await waitUntil { editor.purgedFavoriteIds == ["photo-01"] }
        #expect(editor.unsavedFavorites.isEmpty && editor.failedFavoriteIds.isEmpty)
        editor.dismissPurgedTagNotice()
        editor.dismissPurgedFavoriteNotice()
        #expect(editor.purgedTagPhotoIds.isEmpty && editor.purgedFavoriteIds.isEmpty)
    }

    @Test("고른 사람이 이미 없어졌을 때, 그 선택만 버리고 알리며 같은 사진의 다른 태그를 저장하고 합치기도 마쳐야 한다")
    func dropsChoiceOfMissingTag() async throws {
        let before = try await tagIds(of: "photo-01")
        let (model, editor) = try await failed(["tag-jimin": true, "tag-sea": true], of: "photo-01")
        // 합쳤는데 응답만 받지 못한 상태다.
        _ = try await base.mergePerson(id: "tag-jimin", into: "tag-mom", confirmedCount: 2, changeId: "merge-tag-jimin")
        try await merge(model)
        #expect(try await tagIds(of: "photo-01") == before.union(["tag-sea"]))
        #expect(editor.missingTagPhotoIds == ["photo-01"] && editor.personChanges.count == 1)
        expectNothingUnsaved(editor)
        editor.dismissMissingTagNotice()
        #expect(editor.missingTagPhotoIds.isEmpty)
    }

    @Test("저장하지 못한 태그가 있어도, 이름만 바꾸기와 숨기기는 바로 저장해야 한다")
    func renamesWithUnsavedTags() async throws {
        let (model, editor) = try await failed(["tag-jimin": true], of: "photo-01")
        try await model.save(.person(jimin), as: .new("지민이"), confirmedCount: 2, changeId: "r1")
        try await model.setHidden(true, person: jimin.id)
        #expect(model.loader.value?.hiddenPeople.map(\.tag.name) == ["지민이"])
        #expect(editor.failedTagPhotoIds == ["photo-01"])
    }

    @Test("태그를 저장하지 못한 사진을 합치기 전에 여러 장 바꿨을 때, 즐겨찾기와 태그가 서로 덮지 않고 따로 되돌아가야 한다")
    func keepsBatchChange() async throws {
        var expected = try await Stored(base)
        let (model, editor) = try await failed(["tag-jimin": true], of: "photo-01")
        let target = BatchTarget.favorites(of: expected.photos.filter { ["photo-01", "photo-24"].contains($0.id) })
        try await editor.check(target)
        try await editor.apply(target, changeId: "b1")
        #expect(editor.unsavedTags == ["photo-01": ["tag-jimin": true]])
        try await merge(model)
        #expect(try await tagIds(of: "photo-01").contains("tag-mom"))
        #expect(try await base.allPhotos().filter { ["photo-01", "photo-24"].contains($0.id) }.allSatisfy(\.favorite))

        try await editor.undo(try #require(editor.batchChanges.last))
        #expect(try await tagIds(of: "photo-01").contains("tag-mom"))
        try await model.undo(try #require(editor.personChanges.last))
        expected.photoTags.insert(PhotoTag(photoId: "photo-01", tagId: "tag-jimin"))
        #expect(try await Stored(base) == expected)
    }

    @Test("저장하지 못한 사람이 있는 사진의 태그를 여러 장 바꾸고 합친 뒤 모두 되돌렸을 때, 마지막에 고른 사람만 붙어 있어야 한다", arguments: [true, false])
    func keepsBatchTags(isAddingMom: Bool) async throws {
        var expected = try await Stored(base)
        let (model, editor) = try await failed(["tag-jimin": true], of: "photo-01")
        let photos = expected.photos.filter { ["photo-01", "photo-24"].contains($0.id) }
        let tagIds = Dictionary(grouping: expected.photoTags, by: \.photoId).mapValues { Set($0.map(\.tagId)) }
        let form = BatchTagForm(photos: photos, tags: Array(expected.tags.values), tagIds: tagIds, editor: editor)
        if isAddingMom {
            // 지민은 이번에 바꾸지 않아서 photo-01에 붙이던 것이 남는다.
            form.toggle(try #require(expected.tags["tag-mom"]))
            expected.photoTags.insert(PhotoTag(photoId: "photo-01", tagId: "tag-jimin"))
        } else {
            // 일부에만 붙은 태그라 두 번 눌러야 모두 떼기가 된다. photo-01에 붙이던 것은 잊는다.
            form.toggle(jimin)
            form.toggle(jimin)
        }
        #expect(await form.picker.startSaving()?.value == true)
        #expect(editor.unsavedTags == (isAddingMom ? ["photo-01": ["tag-jimin": true]] : [:]))
        model.loader.applySavedEdits()
        try await merge(model)
        #expect(try await self.tagIds(of: "photo-01").contains("tag-mom") == isAddingMom)

        let batch = try #require(editor.batchChanges.last)
        if !isAddingMom {
            // 먼저 되돌리면 합쳐서 없어진 지민이 붙는다.
            let merged = try await Stored(base)
            await #expect(throws: PhotoRepositoryError.changedLater(["photo-24"])) { try await editor.undo(batch) }
            #expect(try await Stored(base) == merged)
        }
        try await model.undo(try #require(editor.personChanges.last))
        try await editor.undo(batch)
        #expect(try await Stored(base) == expected)
        expectNothingUnsaved(editor)
    }

    @Test("합친 뒤 사진을 완전히 지웠을 때, 그 사진이 든 합치기의 되돌리기만 없어져야 한다", arguments: ["photo-24", "photo-01"])
    func purgeForgetsChange(photoId: Photo.ID) async throws {
        let editor = PhotoEditor(repository: base)
        let model = PeopleModel(repository: base, editor: editor)
        await model.loader.load()
        try await merge(model)
        _ = try await base.trashPhotos([photoId], confirmedCount: 1, changeId: "t1")
        let result = try await editor.purge(PurgeTarget(photos: try await base.trashedPhotos().filter { $0.id == photoId }))
        #expect(result.purgedIds == [photoId])
        #expect(editor.personChanges.isEmpty == (photoId == "photo-24"))
    }

    @Test("숨긴 사람을 합치고 목록을 다시 읽은 뒤 되돌렸을 때, 그 사람이 숨긴 채로 보여야 한다")
    func undoShowsHidden() async throws {
        try await base.setHidden(true, kind: .hiddenPerson, targetIds: ["tag-jimin"])
        let editor = PhotoEditor(repository: base)
        let model = PeopleModel(repository: base, editor: editor)
        await model.loader.load()
        try await merge(model)
        await model.loader.load()
        try await model.undo(try #require(editor.personChanges.last))
        #expect(model.loader.value?.hiddenPeople.map(\.id) == ["tag-jimin"])
    }
}

@MainActor
struct NamingFormTests {
    private let mom = Tag(id: "mom", kind: .person, name: "엄마", status: .fixed)
    private let jimin = Tag(id: "jimin", kind: .person, name: "지민", status: .fixed)
    private let kongi = Tag(id: "kongi", kind: .pet, name: "콩이", status: .fixed)
    private var tags: [Tag] { [mom, jimin, kongi] }
    private let face = NamingSubject.face(UnknownFace(faceIds: ["f"], photoIds: ["p"]))

    @Test("이미 있는 이름을 적었을 때, 같은 사람인지 묻고 고른 다음에만 합쳐야 한다")
    func asksBeforeMerging() {
        for subject in [face, .person(jimin)] {
            let form = NamingForm(subject: subject, name: " 엄마 ")
            #expect(form.submit(among: tags) == nil)
            #expect(form.step == .asking(mom))
            form.confirmSamePerson()
            #expect(form.step == .confirming(.existing("mom")))
        }
    }

    @Test("다른 사람이라고 했을 때, 번호 붙인 이름을 채우고 고친 이름도 있으면 다시 물어야 한다")
    func suggestsNumberedName() {
        let form = NamingForm(subject: .person(jimin), name: "엄마")
        _ = form.submit(among: tags)
        form.chooseDifferentPerson(among: tags)
        #expect(form.step == .editing && form.name == "엄마(2)")
        let second = Tag(id: "mom2", kind: .person, name: "엄마(2)", status: .fixed)
        #expect(form.submit(among: tags + [second]) == nil)
        #expect(form.step == .asking(second))
        form.chooseDifferentPerson(among: tags + [second])
        #expect(form.name == "엄마(3)")
        #expect(form.submit(among: tags + [second]) == .new("엄마(3)"))
    }

    @Test("겹치지 않는 이름일 때, 얼굴은 장 수를 확인받고 이름만 바꾸는 것은 바로 저장해야 한다")
    func confirmsOnlyWhenPhotosChange() {
        let naming = NamingForm(subject: face, name: " 민수 ")
        #expect(naming.submit(among: tags) == nil)
        #expect(naming.step == .confirming(.new("민수")))
        #expect(NamingForm(subject: .person(jimin), name: "지민이").submit(among: tags) == .new("지민이"))
        // 자기 이름이거나 종류가 다르면 묻지 않는다.
        #expect(NamingForm(subject: .person(jimin), name: "지민").submit(among: tags) == .new("지민"))
        #expect(NamingForm(subject: .person(jimin), name: "콩이").submit(among: tags) == .new("콩이"))
        #expect(NamingForm(subject: .newPet, name: "엄마").submit(among: tags) == .new("엄마"))
        #expect(NamingForm(subject: .newPet, name: " ").submit(among: tags) == nil)
    }

    @Test("다시 보낸 이름이 저장됐는데 그 사람이 그사이 합쳐졌을 때, 저장하지 않았다고 하지 않아야 한다")
    func savedButMergedSaysItWasSaved() async {
        let form = NamingForm(subject: face, name: "엄마")
        _ = form.submit(among: tags)
        form.confirmSamePerson()
        #expect(await !form.save(.existing("mom")) { _, _ in throw PhotoRepositoryError.savedButPersonMerged })
        #expect(form.step == .outdated)
        let message = form.saving.errorMessage ?? ""
        #expect(message.contains("저장했어요") && !message.contains("저장하지 않았"))
    }
}

@MainActor
struct PeopleScreenTests {
    private func screen(_ repository: any PhotoRepository, editor: PhotoEditor? = nil) throws -> HostedScreen {
        try HostedScreen(PeopleScreen(repository: repository, editor: editor ?? PhotoEditor(repository: repository)))
    }

    /// 시트는 뒤 화면과 따로 찾아야 해서 시트의 입력창에 쓴다.
    private func type(_ text: String, in screen: HostedScreen) async throws {
        try await waitUntil { screen.window.rootViewController?.presentedViewController?.view.descendant(UITextField.self) != nil }
        let field = try #require(screen.window.rootViewController?.presentedViewController?.view.descendant(UITextField.self))
        field.selectAll(nil)
        field.insertText(text)
    }

    @Test("모르는 얼굴에 이름을 붙였을 때, 장 수를 확인한 뒤에 사람이 생기고 되돌리면 없어져야 한다", .timeLimit(.minutes(1)))
    func namesFace() async throws {
        let repository = MockPhotoRepository(library: try .load(), purgeWait: 0)
        let screen = try screen(repository)
        try await screen.find("사람 2 · 반려동물 1 · 모르는 얼굴 3")
        for label in ["기존 인물", "새 인물", "숨기기", "엄마, 7장", "지민, 2장", "콩이, 14장", "반려동물 추가"] {
            let frame = try await screen.find(label).accessibilityFrame
            #expect(frame.height.rounded() >= 44 && frame.width.rounded() >= 44, "\(label) \(frame)")
        }
        try await screen.tap("새 인물")
        try await type("민수", in: screen)
        try await waitUntil { screen.element("저장")?.isEnabled == true }
        try await screen.tap("저장")
        // 장 수를 확인받는 자리에서 얼굴을 고른다. 처음엔 모두 골라져 있다.
        try await screen.find("4개 중 4개 골랐어요")
        #expect(try await repository.tags().allSatisfy { $0.name != "민수" })
        try await screen.tap("사진 4장에 민수 이름 붙이기")
        try await screen.find("민수, 4장")
        try await waitUntil { screen.window.rootViewController?.presentedViewController == nil }
        try await screen.tap("되돌리기")
        try await screen.find("사진 4장에서 민수 태그를 떼고, 얼굴을 다시 이름 없는 얼굴로 돌려요")
        try await screen.tap("4장 모두 되돌리기")
        try await waitUntil { screen.window.rootViewController?.presentedViewController == nil }
        try await screen.find("사람 2 · 반려동물 1 · 모르는 얼굴 3")
        #expect(!screen.exists("민수, 4장"))
    }

    @Test("이름을 바꾸고 숨겼을 때, 그 사람만 바뀌고 숨긴 인물에서 다시 보이게 할 수 있어야 한다", .timeLimit(.minutes(1)))
    func renamesAndHides() async throws {
        let repository = MockPhotoRepository(library: try .load(), purgeWait: 0)
        let screen = try screen(repository)
        try await screen.tap("지민, 2장")
        try await screen.tap("이름 · 숨기기")
        try await type("지민이", in: screen)
        try await waitUntil { screen.element("저장")?.isEnabled == true }
        try await screen.tap("저장")
        try await waitUntil { screen.window.rootViewController?.presentedViewController == nil }
        try await screen.find("가운데 지민이, 2장")
        try await screen.tap("이름 · 숨기기")
        try await screen.tap("인물 탭에서 숨기기")
        try await waitUntil { screen.window.rootViewController?.presentedViewController == nil }
        try await screen.find("숨김")
        try await screen.back(to: "인물")
        try await screen.find("사람 1 · 반려동물 1 · 모르는 얼굴 3")
        #expect(screen.exists("엄마, 7장") && !screen.exists("지민이, 2장"))
        try await screen.tap("숨긴 인물")
        try await screen.tap("지민이 다시 보이기")
        try await screen.find("숨긴 인물이 없어요")
        #expect(try await repository.photoTags().filter { $0.tagId == "tag-jimin" }.count == 2)
    }

    @Test("이름을 이미 있는 이름으로 바꿨을 때, 누구인지 보여주고 물은 뒤에 합치고 남은 사람의 사진을 열어야 한다", .timeLimit(.minutes(1)))
    func mergesFromRename() async throws {
        let repository = MockPhotoRepository(library: try .load(), purgeWait: 0)
        let before = try await Stored(repository)
        let screen = try screen(repository)
        try await screen.tap("지민, 2장")
        try await screen.tap("이름 · 숨기기")
        try await type("엄마", in: screen)
        try await waitUntil { screen.element("저장")?.isEnabled == true }
        try await screen.tap("저장")
        try await screen.find("이미 있는 이름이에요. 같은 사람인가요?")
        try await screen.find("7장")
        try await screen.tap("같은 사람이에요")
        try await screen.find("지민의 사진 2장을 엄마에게 합쳐요. 합치면 엄마만 남아요")
        #expect(try await Stored(repository) == before)
        try await screen.tap("2장 합치기")
        try await waitUntil { screen.window.rootViewController?.presentedViewController == nil }
        try await screen.find("가운데 엄마, 9장")
        try await screen.find("지민 → 엄마 · 합쳤어요")
        try await screen.tap("되돌리기")
        try await screen.find("사진 2장을 엄마에게 합치기 전으로 돌려요. 지민 이름도 다시 생겨요")
        try await screen.tap("2장 모두 되돌리기")
        // 확인 창은 누르자마자 닫히고 되돌리기는 그 뒤에 끝난다. 끝나면 알림이 사라진다.
        try await waitUntil { !screen.exists("지민 → 엄마 · 합쳤어요") }
        #expect(try await Stored(repository) == before)
    }

    @Test("저장하지 못한 태그가 있는 사람을 합칠 때, 시트에 이유가 나오고 태그를 저장한 뒤의 장 수를 다시 확인받아야 한다", .timeLimit(.minutes(1)))
    func confirmsCountAfterSavingTags() async throws {
        let base = MockPhotoRepository(library: try .load(), purgeWait: 0)
        let repository = ScriptedRepository(base: base, editStep: { $0 <= 2 ? .fail : .normal })
        let editor = PhotoEditor(repository: repository)
        editor.setTag("tag-jimin", isOn: true, for: "photo-01")
        try await waitUntil { editor.failedTagPhotoIds == ["photo-01"] }
        let screen = try screen(repository, editor: editor)
        try await screen.tap("지민, 2장")
        try await screen.tap("이름 · 숨기기")
        try await type("엄마", in: screen)
        try await waitUntil { screen.element("저장")?.isEnabled == true }
        try await screen.tap("저장")
        try await screen.tap("같은 사람이에요")
        try await screen.tap("2장 합치기")
        try await screen.find("아직 저장하지 못한 태그가 있어요. 태그를 먼저 저장해야 해서 이름은 바꾸지 않았어요. 다시 시도해 주세요")
        try await screen.tap("2장 합치기")
        try await screen.find("저장하지 못했던 태그를 저장해서 사진의 장 수가 달라졌어요. 장 수를 다시 확인해 주세요")
        #expect(try await base.tags().contains { $0.id == "tag-jimin" })
        try await screen.tap("3장 합치기")
        try await waitUntil { screen.window.rootViewController?.presentedViewController == nil }
        try await screen.find("가운데 엄마, 10장")
    }

    @Test("모르는 얼굴을 숨겼을 때, 그 얼굴만 숨고 다음 얼굴이 나와야 한다", .timeLimit(.minutes(1)))
    func hidesFace() async throws {
        let repository = MockPhotoRepository(library: try .load(), purgeWait: 0)
        let screen = try screen(repository)
        try await screen.find("사진 4장")
        try await screen.tap("숨기기")
        try await screen.find("사진 2장")
        #expect(Set(try await repository.dismissedSuggestions().map(\.targetId)) == strangerIds)
    }
}

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

private typealias Tag = Chaenpics.Tag

private let strangerIds: Set<Face.ID> = ["face-a-1", "face-a-2", "face-a-3", "face-a-4"]
private let strangerPhotoIds: Set<Photo.ID> = ["photo-28", "photo-29", "photo-31", "photo-39"]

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

    init() throws { repository = MockPhotoRepository(library: try .load()) }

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
        repository = MockPhotoRepository(library: library)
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

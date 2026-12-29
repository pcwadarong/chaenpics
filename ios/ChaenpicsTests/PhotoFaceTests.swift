import Foundation
import Testing
@testable import Chaenpics

private typealias Tag = Chaenpics.Tag

/// 사진 정보의 얼굴 칸과, 거기서 붙이고 떼는 이름.
@MainActor
struct PhotoFaceTests {
    private let repository: MockPhotoRepository
    private let editor: PhotoEditor

    init() throws {
        repository = MockPhotoRepository(library: try .load())
        editor = PhotoEditor(repository: repository)
    }

    private func photoLibrary() async throws -> Loader<PhotoLibrary> {
        let loader = PhotoLibrary.loader(repository: repository, editor: editor)
        await loader.load()
        _ = try #require(loader.value)
        return loader
    }

    private func loadedPeople() async throws -> PeopleModel {
        let model = PeopleModel(repository: repository, editor: editor, rejections: NameSuggestionRejections(suiteName: "photo-face-\(UUID().uuidString)"))
        await model.loader.load()
        _ = try #require(model.loader.value)
        return model
    }

    private static func face(_ id: Face.ID, in photoId: Photo.ID, x: Double = 0.5) -> UnknownFace {
        UnknownFace(members: [.init(id: id, photoId: photoId, box: FaceBox(x: x, y: 0.2, width: 0.2, height: 0.2))])
    }

    @Test("사진의 얼굴은 왼쪽부터이고, 숨긴 이름 없는 얼굴은 없고, 숨긴 사람의 얼굴은 이름으로 있어야 한다")
    func listsFaces() {
        let mom = Tag(id: "tag-mom", kind: .person, name: "엄마", status: .fixed)
        let box = { (x: Double) in FaceBox(x: x, y: 0.2, width: 0.1, height: 0.1) }
        let library = PhotoLibrary(
            photos: [], folders: [], tags: [mom], photoTags: [], memos: [], links: [],
            faces: [
                Face(id: "right", photoId: "p", tagId: nil, embedding: nil, bbox: box(0.7)),
                Face(id: "hidden", photoId: "p", tagId: nil, embedding: nil, bbox: box(0.5)),
                Face(id: "mom", photoId: "p", tagId: "tag-mom", embedding: nil, bbox: box(0.1)),
                Face(id: "nowhere", photoId: "p", tagId: nil, embedding: nil),
                Face(id: "other", photoId: "q", tagId: nil, embedding: nil, bbox: box(0.1)),
            ],
            dismissed: [
                DismissedSuggestion(kind: .hiddenFace, targetId: "hidden", dismissedAt: .now),
                DismissedSuggestion(kind: .hiddenPerson, targetId: "tag-mom", dismissedAt: .now),
            ]
        )
        let faces = library.faces(of: "p")
        #expect(faces.map(\.id) == ["mom", "right", "nowhere"])
        #expect(faces.map(\.person?.name) == ["엄마", nil, nil])
    }

    @Test("사진 정보에서 얼굴에 이름을 붙였을 때, 그 사진의 얼굴 칸과 다른 탭의 인물 값이 함께 바뀌어야 한다")
    func namingReachesOtherScreens() async throws {
        let photos = try await photoLibrary()
        let photoTab = try await loadedPeople()
        let peopleTab = try await loadedPeople()
        #expect(photos.value?.faces(of: "photo-28").map(\.person?.id) == ["tag-mom", nil])

        try await photoTab.save(
            .face(Self.face("face-a-1", in: "photo-28", x: 0.6)), as: .existing("tag-jimin"), confirmedCount: 1, changeId: "c1"
        )
        photos.applySavedEdits()
        peopleTab.loader.applySavedEdits()

        #expect(photos.value?.faces(of: "photo-28").map(\.person?.id) == ["tag-mom", "tag-jimin"])
        #expect(photos.value?.info(of: "photo-28")?.tags.contains { $0.id == "tag-jimin" } == true)
        // 다른 탭의 인물 값도 그 얼굴을 더는 이름 없는 얼굴로 묻지 않는다.
        #expect(peopleTab.loader.value?.unknownFaces.contains { $0.faceIds.contains("face-a-1") } == false)
        #expect(editor.personChanges.last?.id == "c1")
    }

    @Test("그 사람의 태그가 손으로 붙어 있는 사진에서 이름을 붙였다 되돌렸을 때, 태그는 하나이고 되돌려도 남아야 한다")
    func keepsManualTag() async throws {
        _ = try await repository.editTags(["tag-jimin": true], of: ["photo-29"], confirmedCount: 1)
        let photos = try await photoLibrary()
        let model = try await loadedPeople()

        try await model.save(
            .face(Self.face("face-a-2", in: "photo-29", x: 0.6)), as: .existing("tag-jimin"), confirmedCount: 1, changeId: "c1"
        )
        let change = try #require(editor.personChanges.last)
        // 이미 붙어 있던 태그는 이 이름 붙이기의 것이 아니다.
        #expect(change.photoIds.isEmpty)
        photos.applySavedEdits()
        #expect(photos.value?.faces(of: "photo-29").first?.person?.id == "tag-jimin")
        #expect(photos.value?.info(of: "photo-29")?.tags.filter { $0.id == "tag-jimin" }.count == 1)

        try await model.undo(change)
        photos.applySavedEdits()
        #expect(photos.value?.faces(of: "photo-29").first?.person == nil)
        #expect(try await repository.photoTags().contains(PhotoTag(photoId: "photo-29", tagId: "tag-jimin")))
        #expect(photos.value?.info(of: "photo-29")?.tags.contains { $0.id == "tag-jimin" } == true)
    }

    @Test("이름 붙은 얼굴에서 그 사람을 뗐을 때, 그 얼굴만 이름이 없어지고 다른 얼굴이 없으면 태그도 떨어져야 한다")
    func unnamesOneFace() async throws {
        let photos = try await photoLibrary()
        let library = try #require(photos.value)
        let mom = try #require(library.faces(of: "photo-28").first)
        let target = try #require(library.unnameTarget(of: mom))
        #expect(target.faceIds == ["face-mom-1"])
        #expect(target.untaggedPhotoIds == ["photo-28"])
        #expect(library.unnameTarget(of: try #require(library.faces(of: "photo-28").last)) == nil)

        // 인물 값을 읽지 않은 탭의 것이어도 뗄 수 있다.
        let model = PeopleModel(repository: repository, editor: editor, rejections: NameSuggestionRejections(suiteName: "photo-face-\(UUID().uuidString)"))
        await model.unname(target)
        #expect(model.unnameFailure == nil)
        photos.applySavedEdits()
        #expect(photos.value?.faces(of: "photo-28").map(\.person) == [nil, nil])
        #expect(photos.value?.info(of: "photo-28")?.tags.contains { $0.id == "tag-mom" } == false)
        #expect(editor.personChanges.last?.isUnname == true)
    }

    @Test("이 사진에 그 사람의 얼굴이 하나 더 있을 때, 하나를 떼도 태그는 떨어지지 않게 보내야 한다")
    func keepsTagWithOtherFace() async throws {
        let photo = try #require(try await repository.allPhotos().first)
        let mom = Tag(id: "tag-mom", kind: .person, name: "엄마", status: .fixed)
        let library = PhotoLibrary(
            photos: [photo], folders: [], tags: [mom], photoTags: [PhotoTag(photoId: photo.id, tagId: "tag-mom")],
            memos: [], links: [],
            faces: [
                Face(id: "a", photoId: photo.id, tagId: "tag-mom", embedding: nil),
                Face(id: "b", photoId: photo.id, tagId: "tag-mom", embedding: nil),
            ]
        )
        let target = library.unnameTarget(of: library.faces(of: photo.id)[0])
        #expect(target?.faceIds == ["a"])
        #expect(target?.untaggedPhotoIds.isEmpty == true)
    }
}

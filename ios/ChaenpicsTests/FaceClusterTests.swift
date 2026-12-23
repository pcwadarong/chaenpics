import Foundation
import Testing
@testable import Chaenpics

/// 인물 탭의 "이 얼굴 누구예요?" 묶음. 한 묶음에 이름을 붙이면 묶음의 사진 전부에 같은 태그가 붙어서,
/// 다른 사람이 한 묶음에 들어가면 여러 장에 틀린 이름이 붙는다.
struct UnknownFaceGroupTests {
    /// 목데이터 사진과 태그에 얼굴만 바꿔 넣는다.
    private func people(_ faces: [Face], dismissed: [DismissedSuggestion] = []) throws -> People {
        let library = try MockLibrary.load()
        return People(
            photos: library.photos, folders: library.folders, tags: library.tags, photoTags: library.photoTags,
            faces: faces, dismissed: dismissed
        )
    }

    @Test("벡터가 빈 얼굴이 여러 장에 있을 때, 한 묶음이 되지 않고 얼굴마다 따로 보여야 한다")
    func emptyVectorsStayApart() throws {
        // 모델이 없을 때 폰이 올린 얼굴은 모두 `[]`이다(PR 120). 같은 사람인지 모른다.
        let faces = ["photo-01", "photo-02", "photo-03"].enumerated().map { index, photoId in
            Face(id: "face-\(index)", photoId: photoId, tagId: nil, embedding: [])
        }
        let people = try people(faces)
        #expect(people.unknownFaces.map(\.faceIds).sorted { $0.first! < $1.first! } == [["face-0"], ["face-1"], ["face-2"]])
    }

    @Test("벡터가 없는 얼굴과 빈 얼굴이 섞여 있을 때, 서로도 묶이지 않아야 한다")
    func missingAndEmptyStayApart() throws {
        let people = try people([
            Face(id: "face-0", photoId: "photo-01", tagId: nil, embedding: nil),
            Face(id: "face-1", photoId: "photo-02", tagId: nil, embedding: nil),
            Face(id: "face-2", photoId: "photo-03", tagId: nil, embedding: []),
        ])
        #expect(people.unknownFaces.count == 3 && people.unknownFaces.allSatisfy { $0.faceIds.count == 1 })
    }

    @Test("숨긴 빈 얼굴이 여러 개일 때, 숨긴 목록에서도 얼굴마다 따로 보여야 한다")
    func hiddenEmptyVectorsStayApart() throws {
        let faces = ["photo-01", "photo-02"].enumerated().map { index, photoId in
            Face(id: "face-\(index)", photoId: photoId, tagId: nil, embedding: [])
        }
        let dismissed = faces.map { DismissedSuggestion(kind: .hiddenFace, targetId: $0.id, dismissedAt: .distantPast) }
        let people = try people(faces, dismissed: dismissed)
        #expect(people.unknownFaces.isEmpty && people.hiddenFaces.count == 2)
    }
}

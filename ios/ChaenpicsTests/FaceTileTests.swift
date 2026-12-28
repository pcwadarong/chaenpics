import CoreGraphics
import Testing
@testable import Chaenpics

struct FaceCropTests {
    private let square = CGSize(width: 400, height: 400)

    @Test("가운데 얼굴일 때, 얼굴 둘레에 얼굴 크기의 4분의 1씩 여유를 두고 잘라야 한다")
    func addsMargin() {
        let rect = FaceCrop.rect(of: FaceBox(x: 0.4, y: 0.4, width: 0.2, height: 0.2), in: square, aspect: 1)
        #expect(rect == CGRect(x: 140, y: 140, width: 120, height: 120))
    }

    @Test("타일이 네모가 아닐 때, 잘라낸 사각형도 타일과 같은 비율이어야 한다")
    func keepsTileAspect() throws {
        let aspect = 70.0 / 60.0
        let rect = try #require(FaceCrop.rect(of: FaceBox(x: 0.4, y: 0.3, width: 0.1, height: 0.2), in: square, aspect: aspect))
        #expect(abs(rect.width / rect.height - aspect) < 1e-9)
        #expect(rect.contains(CGRect(x: 160, y: 120, width: 40, height: 80)))
    }

    @Test("얼굴이 사진 가장자리에 있을 때, 잘라낸 사각형이 사진 밖으로 나가지 않아야 한다")
    func staysInsideAtEdges() {
        let size = CGSize(width: 400, height: 300)
        #expect(FaceCrop.rect(of: FaceBox(x: 0, y: 0, width: 0.1, height: 0.1), in: size, aspect: 1)
            == CGRect(x: 0, y: 0, width: 60, height: 60))
        #expect(FaceCrop.rect(of: FaceBox(x: 0.9, y: 0.9, width: 0.1, height: 0.1), in: size, aspect: 1)
            == CGRect(x: 340, y: 240, width: 60, height: 60))
    }

    @Test("얼굴이 사진만큼 클 때, 여유를 줄여 사진 안에서 타일 비율로 잘라야 한다")
    func shrinksBigFace() {
        let rect = FaceCrop.rect(of: FaceBox(x: 0, y: 0, width: 1, height: 1), in: CGSize(width: 400, height: 300), aspect: 1)
        #expect(rect == CGRect(x: 50, y: 0, width: 300, height: 300))
    }

    @Test("얼굴 위치가 사진 밖으로 걸쳐 있을 때, 사진 안의 부분만 보고 잘라야 한다")
    func clipsBoxToPhoto() throws {
        let rect = try #require(FaceCrop.rect(of: FaceBox(x: 0.9, y: -0.1, width: 0.3, height: 0.2), in: square, aspect: 1))
        #expect(CGRect(origin: .zero, size: square).contains(rect))
        #expect(rect.contains(CGRect(x: 360, y: 0, width: 40, height: 40)))
    }

    @Test("어떤 얼굴 위치와 타일 비율이어도, 사진 안에서 타일 비율로 잘라야 한다")
    func alwaysInsideWithAspect() throws {
        let size = CGSize(width: 512, height: 384)
        let bounds = CGRect(origin: .zero, size: size)
        let steps = [0, 0.05, 0.3, 0.6, 0.95]
        for x in steps {
            for y in steps {
                for side in [0.01, 0.2, 0.7, 1] {
                    for aspect in [0.5, 1, 70.0 / 60.0, 3] {
                        let box = FaceBox(x: x, y: y, width: side, height: side * 0.8)
                        let rect = try #require(FaceCrop.rect(of: box, in: size, aspect: aspect))
                        #expect(bounds.insetBy(dx: -1e-9, dy: -1e-9).contains(rect), "\(box) \(aspect)")
                        #expect(abs(rect.width / rect.height - aspect) < 1e-9, "\(box) \(aspect)")
                    }
                }
            }
        }
    }

    @Test("얼굴 위치를 모르거나 넓이가 없을 때, nil이라 사진 전체를 보여줘야 한다")
    func fallsBackToWholePhoto() {
        let box = FaceBox(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        #expect(FaceCrop.rect(of: nil, in: square, aspect: 1) == nil)
        #expect(FaceCrop.rect(of: FaceBox(x: 0.4, y: 0.4, width: 0, height: 0.2), in: square, aspect: 1) == nil)
        #expect(FaceCrop.rect(of: FaceBox(x: 1.2, y: 0.4, width: 0.2, height: 0.2), in: square, aspect: 1) == nil)
        #expect(FaceCrop.rect(of: FaceBox(x: .nan, y: 0.4, width: 0.2, height: 0.2), in: square, aspect: 1) == nil)
        #expect(FaceCrop.rect(of: box, in: .zero, aspect: 1) == nil)
        // 칸의 크기가 아직 0이면 비율이 0이나 NaN이다.
        #expect(FaceCrop.rect(of: box, in: square, aspect: 0) == nil)
        #expect(FaceCrop.rect(of: box, in: square, aspect: .nan) == nil)
        #expect(FaceCrop.rect(of: box, in: square, aspect: .infinity) == nil)
    }
}

struct FaceTileBoxTests {
    private func people(faces: (inout [Face]) -> Void = { _ in }) throws -> People {
        var library = try MockLibrary.load()
        faces(&library.faces)
        return People(
            photos: library.photos, folders: library.folders, tags: library.tags, photoTags: library.photoTags,
            faces: library.faces, dismissed: library.dismissedSuggestions
        )
    }

    @Test("이름 붙은 얼굴이 있을 때, 사람 타일이 그 사진의 얼굴 위치를 가져야 한다")
    func personTileHasFace() throws {
        let people = try people()
        let mom = try #require(people.person("tag-mom"))
        #expect(["photo-28", "photo-34", "photo-40"].contains(mom.facePhotoId))
        #expect(mom.faceBox == FaceBox(x: 0.3, y: 0.2, width: 0.2, height: 0.2))
        // 얼굴이 없는 반려동물은 사진 전체다.
        #expect(try #require(people.person("tag-kongi")).faceBox == nil)
    }

    @Test("이름 없는 얼굴일 때, 사진마다 그 얼굴의 위치를 가져야 한다")
    func unknownFaceHasBoxPerPhoto() throws {
        let face = try #require(try people().unknownFaces.first { $0.photoIds.contains("photo-28") })
        // photo-28에는 엄마 얼굴(0.3)도 있지만 이 얼굴의 위치(0.6)여야 한다.
        #expect(face.boxes == Dictionary(uniqueKeysWithValues: face.photoIds.map {
            ($0, FaceBox(x: 0.6, y: 0.2, width: 0.2, height: 0.2))
        }))
    }

    @Test("얼굴 위치를 모르는 얼굴일 때, 그 사진만 위치 없이 남아야 한다")
    func keepsFaceWithoutBox() throws {
        let people = try people { faces in
            for index in faces.indices where ["face-a-2", "face-mom-1", "face-mom-2", "face-mom-3"].contains(faces[index].id) {
                faces[index].bbox = nil
            }
        }
        let face = try #require(people.unknownFaces.first { $0.photoIds.contains("photo-29") })
        #expect(face.photoIds.count == 4 && face.boxes.count == 3 && face.boxes["photo-29"] == nil)
        let mom = try #require(people.person("tag-mom"))
        #expect(mom.facePhotoId != nil && mom.faceBox == nil)
    }

    @Test("위치를 아는 얼굴이 있는 사진이 있을 때, 사람 타일이 그 사진을 먼저 골라야 한다")
    func personTilePrefersPhotoWithBox() throws {
        let box = FaceBox(x: 0.3, y: 0.2, width: 0.2, height: 0.2)
        let photos = ["photo-28", "photo-34", "photo-40"]
        let newest = try #require(try people().person("tag-mom")?.facePhotoId)
        let people = try people { faces in
            for index in faces.indices where faces[index].tagId == "tag-mom" {
                faces[index].bbox = faces[index].photoId == newest ? nil : box
            }
        }
        let mom = try #require(people.person("tag-mom"))
        #expect(mom.facePhotoId != newest && photos.contains(mom.facePhotoId ?? "") && mom.faceBox == box)
    }

    @Test("한 사진에 같은 사람의 얼굴이 둘일 때, 위치를 아는 얼굴 중 id가 앞선 것을 보여줘야 한다")
    func picksFirstFaceInPhoto() throws {
        let first = FaceBox(x: 0.1, y: 0.1, width: 0.1, height: 0.1)
        let people = try people { faces in
            // 위치 없는 얼굴이 id가 앞서도 건너뛴다.
            faces.append(Face(id: "face-a-0", photoId: "photo-28", tagId: nil, embedding: [0.2, 0.1, 0.9]))
            faces.append(Face(id: "face-a-00", photoId: "photo-28", tagId: nil, embedding: [0.2, 0.1, 0.9], bbox: first))
        }
        let face = try #require(people.unknownFaces.first { $0.photoIds.contains("photo-28") })
        #expect(face.boxes["photo-28"] == first)
    }
}

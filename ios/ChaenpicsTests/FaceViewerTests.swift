import CoreGraphics
import Testing
import UIKit
@testable import Chaenpics

/// 얼굴을 크게 볼 때 어느 얼굴에 표시를 두는지(`FaceViewer.markFrame`)와, 보는 중에 추천이 바뀌면 어느 얼굴로 옮기는지.
@MainActor
struct FaceViewerTests {
    /// 400×300 자리에 가로 4:3 사진이 꼭 맞는다. 사진 한 장에 얼굴이 둘이다(목데이터 photo-28처럼 왼쪽 0.3, 오른쪽 0.6).
    private let bounds = CGSize(width: 400, height: 300)
    private let fitted = CGSize(width: 400, height: 300)
    private let left = FaceBox(x: 0.3, y: 0.2, width: 0.2, height: 0.2)
    private let right = FaceBox(x: 0.6, y: 0.2, width: 0.2, height: 0.2)

    private func faceRect(_ box: FaceBox) -> CGRect {
        CGRect(x: box.x * fitted.width, y: box.y * fitted.height, width: box.width * fitted.width, height: box.height * fitted.height)
    }

    @Test func marksOnlyTheChosenFaceAndLeavesItUncovered() {
        let mark = FaceViewer.markFrame(of: right, fitted: fitted, bounds: bounds, zoom: PhotoZoom())
        let face = faceRect(right)
        // 선은 얼굴 상자 바깥에 있다. 안쪽 가장자리가 얼굴에 닿지 않는다.
        let inner = mark.insetBy(dx: Theme.Shape.faceOutline, dy: Theme.Shape.faceOutline)
        #expect(inner.contains(face))
        #expect(inner != face)
        // 같은 사진의 다른 얼굴은 표시 안에 들지 않는다.
        #expect(!mark.intersects(faceRect(left)))
    }

    @Test func markFollowsZoom() {
        let zoom = PhotoZoom(scale: 2, offset: CGSize(width: -100, height: 20))
        let mark = FaceViewer.markFrame(of: right, fitted: fitted, bounds: bounds, zoom: zoom)
        // 얼굴 가운데(280, 90)는 화면 가운데(200, 150)에서 (80, -60). 2배로 키우고 옮기면 (200+160-100, 150-120+20).
        #expect(abs(mark.midX - 260) < 0.001)
        #expect(abs(mark.midY - 50) < 0.001)
        let gap = 2 * (3 + Theme.Shape.faceOutline)
        #expect(abs(mark.width - (80 * 2 + gap)) < 0.001)
        #expect(abs(mark.height - (60 * 2 + gap)) < 0.001)
    }

    @Test func keepsShownFaceWhenItStays() {
        #expect(FaceViewer.face(following: "b", from: ["a", "b", "c"], to: ["b", "c"]) == "b")
    }

    /// 보던 얼굴이 빠지면 같은 자리의 얼굴로 간다. 뒤로 밀려난 얼굴이 아니라 그 자리에 새로 온 얼굴이다.
    @Test func movesToSamePlaceWhenShownFaceLeaves() {
        #expect(FaceViewer.face(following: "b", from: ["a", "b", "c"], to: ["a", "c"]) == "c")
        #expect(FaceViewer.face(following: "c", from: ["a", "b", "c"], to: ["a", "b"]) == "b")
        #expect(FaceViewer.face(following: "c", from: ["a", "b", "c"], to: []) == nil)
    }

    /// 세로 사진은 자리의 가운데에 좁게 맞는다. 표시는 옆 여백이 아니라 사진 안의 얼굴 둘레에 온다.
    @Test func marksFaceOnPortraitPhoto() {
        let fitted = CGSize(width: 225, height: 300)
        let box = FaceBox(x: 0.5, y: 0.1, width: 0.2, height: 0.15)
        let mark = FaceViewer.markFrame(of: box, fitted: fitted, bounds: bounds, zoom: PhotoZoom())
        // 사진은 x 87.5~312.5. 얼굴 상자는 x 87.5+112.5 = 200 ~ 245, y 30 ~ 75.
        let face = CGRect(x: 200, y: 30, width: 45, height: 45)
        let inner = mark.insetBy(dx: Theme.Shape.faceOutline, dy: Theme.Shape.faceOutline)
        #expect(inner.contains(face))
        #expect(abs(mark.midX - face.midX) < 0.001)
        #expect(abs(mark.midY - face.midY) < 0.001)
    }

    /// 넘어간 얼굴이 바뀌기 전 목록에도 없었으면 처음 얼굴로 간다. 빈 장에 멈추지 않는다.
    @Test func movesToFirstWhenShownFaceWasNotInOldList() {
        #expect(FaceViewer.face(following: "x", from: ["a", "b"], to: ["b", "c"]) == "b")
        #expect(FaceViewer.face(following: "x", from: [], to: ["c"]) == "c")
    }

    /// 크게 보기는 얼굴 위치가 편집 전 원본의 것이라 편집을 입히지 않고 받는다. 사진 화면은 편집을 입힌다.
    @Test func viewerOriginalSkipsEdit() async throws {
        let repository = MockPhotoRepository(library: try .load())
        var photo = try await repository.photo(id: "photo-28")
        #expect(!photo.isVideoFile)
        #expect(photo.width != photo.height)
        photo.editJson = #"{"v":1,"turns":1}"#

        let edited = ZoomedOriginal(repository: repository)
        edited.load(photo)
        try await waitUntil { edited.image != nil || edited.failed }
        let raw = ZoomedOriginal(repository: repository, appliesEdit: false)
        raw.load(photo)
        try await waitUntil { raw.image != nil || raw.failed }

        let turned = try #require(edited.image?.size)
        let original = try #require(raw.image?.size)
        // 90도 돌린 편집은 가로세로가 바뀐다. 편집 없이 받은 것은 원본의 방향 그대로다.
        #expect((original.width > original.height) == (photo.width > photo.height))
        #expect((turned.width > turned.height) != (photo.width > photo.height))
    }

    /// 크게 보기에서 사진 다음에 동영상 장으로 넘어가면 앞 사진의 원본을 놓는다. 남으면 동영상 장 위에 앞 사진이 그려질 수 있다.
    @Test func videoReleasesPreviousOriginal() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let photo = try await repository.photo(id: "photo-28")
        let video = try #require(try await repository.allPhotos().first(where: \.isVideoFile))
        let zoom = ZoomedOriginal(repository: repository, appliesEdit: false)
        zoom.load(photo)
        try await waitUntil { zoom.image != nil || zoom.failed }
        #expect(zoom.photoId == photo.id)

        zoom.load(video)
        #expect(zoom.photoId == nil)
        #expect(zoom.image == nil)
        #expect(zoom.image(of: photo.id, editJson: nil) == nil)
    }

    private func recommendation(_ ids: [Face.ID], prechecked: Set<Face.ID>) -> FaceRecommendation {
        FaceRecommendation(
            face: UnknownFace(members: ids.map { .init(id: $0, photoId: "photo-\($0)", box: nil) }), distance: 0.3, prechecked: prechecked
        )
    }

    /// 크게 보기에서 고른 얼굴은 사용자가 고른 것이다. 추천이 바뀌어 그 얼굴이 미리 고를 얼굴에서 빠져도 그대로 고른 채로 둔다.
    /// 앱이 미리 고르기만 한 얼굴은 같은 경우 뺀다.
    @Test func viewerPickSurvivesRecommendationChange() {
        var picks = SimilarFacePicks([recommendation(["a", "b", "c"], prechecked: ["a", "b"])])
        #expect(picks.picked == ["a", "b"])
        // 크게 보기에서 c를 고르고, 미리 골라 둔 b를 한 번 뺐다가 다시 골랐다.
        picks.userSet(picks.picked.union(["c"]))
        picks.userSet(picks.picked.subtracting(["b"]))
        picks.userSet(picks.picked.union(["b"]))
        // 다시 재서 아무것도 미리 고르지 않게 됐다.
        picks.sync([recommendation(["a", "b", "c"], prechecked: [])], isRemeasuring: false)
        #expect(picks.picked == ["b", "c"])
        // 다음 추천에서 c가 빠지면 c도 빠진다. 보이지 않는 얼굴에는 이름을 붙이지 않는다.
        picks.sync([recommendation(["b"], prechecked: [])], isRemeasuring: false)
        #expect(picks.picked == ["b"])
    }

    /// 읽기를 모두 붙잡아 두고, 시험이 정한 순서로 끝낸다.
    private final class Reads: @unchecked Sendable {
        var held: [CheckedContinuation<UIImage, any Error>] = []
    }

    /// 멀리 넘겼다 돌아와 다시 읽는 사이 앞의 읽기가 늦게 실패해도, 새 읽기의 그림이 남아야 한다.
    /// 앞의 실패가 새 읽기가 끝나기 전에 오는 순서가 문제다. 그 실패가 `.loading`을 `.failed`로 덮으면 새 그림이 와도 쓰지 않았다.
    @Test func lateFailureOfOldReadDoesNotOverwriteNewRead() async throws {
        let reads = Reads()
        let image = UIImage()
        let thumbnails = FaceThumbnails { _ in
            try await withCheckedThrowingContinuation { continuation in
                Task { @MainActor in reads.held.append(continuation) }
            }
        }
        thumbnails.show(["p"])
        try await waitUntil { reads.held.count == 1 }
        // 멀리 넘겨 놓았다가 돌아와 다시 읽는다.
        thumbnails.show([])
        thumbnails.show(["p"])
        try await waitUntil { reads.held.count == 2 }
        reads.held[0].resume(throwing: CancellationError())
        try await Task.sleep(for: .milliseconds(50))
        if case .failed = thumbnails.images["p"] { Issue.record("앞의 읽기가 늦게 실패해 새 읽기를 덮었다") }
        reads.held[1].resume(returning: image)
        try await waitUntil { if case .loaded = thumbnails.images["p"] { true } else { false } }
        guard case .loaded(let shown) = thumbnails.images["p"] else { return }
        #expect(shown === image)
    }
}

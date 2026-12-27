import CoreGraphics
import Foundation
import Testing
@testable import Chaenpics

private func edit(turns: Int = 0, flip: Bool = false, angle: Double = 0, crop: PhotoEdit.Crop = .whole) -> PhotoEdit {
    var edit = PhotoEdit()
    edit.turns = turns
    edit.flip = flip
    edit.angle = angle
    edit.crop = crop
    return edit
}

private func close(_ a: PhotoEdit.Crop, _ b: PhotoEdit.Crop) -> Bool {
    abs(a.x - b.x) < 1e-9 && abs(a.y - b.y) < 1e-9 && abs(a.w - b.w) < 1e-9 && abs(a.h - b.h) < 1e-9
}

/// 원본에서 보이는 네 귀퉁이를 순서 없이 견준다. 돌리기와 반전은 보이는 부분을 바꾸지 않고 놓는 방향만 바꾼다.
private func sameRegion(_ a: PhotoEdit, _ b: PhotoEdit, in size: CGSize) -> Bool {
    let left = a.corners(in: size), right = b.corners(in: size)
    return left.allSatisfy { point in right.contains { abs($0.x - point.x) <= 0.5 && abs($0.y - point.y) <= 0.5 } }
}

/// 끝난 기준: docs/PHOTO_EDIT.md 1-4 버튼 규칙 표.
@Suite(.timeLimit(.minutes(1)))
struct PhotoEditButtonTests {
    let crop = PhotoEdit.Crop(x: 0.1, y: 0.2, w: 0.3, h: 0.5)

    @Test func flipFollowsTheTable() {
        var value = edit(turns: 1, angle: 3.5, crop: crop)
        value.flipHorizontally()
        #expect(value.flip)
        #expect(value.turns == 3)
        #expect(value.angle == -3.5)
        #expect(close(value.crop, .init(x: 0.6, y: 0.2, w: 0.3, h: 0.5)))
    }

    @Test func turnFollowsTheTable() {
        var value = edit(turns: 3, flip: true, angle: -7, crop: crop)
        value.turnClockwise()
        #expect(value.turns == 0)
        #expect(value.flip)
        #expect(value.angle == -7)
        // (x, y, w, h) → (1 − y − h, x, h, w)
        #expect(close(value.crop, .init(x: 0.3, y: 0.1, w: 0.5, h: 0.3)))
    }

    @Test func pressingTwiceOrFourTimesComesBack() {
        let start = edit(turns: 2, angle: 12.3, crop: crop)
        var flipped = start
        flipped.flipHorizontally()
        flipped.flipHorizontally()
        #expect(flipped.turns == start.turns && flipped.flip == start.flip && flipped.angle == start.angle)
        #expect(close(flipped.crop, start.crop))

        var turned = start
        for _ in 0..<4 { turned.turnClockwise() }
        #expect(turned.turns == start.turns && turned.angle == start.angle)
        #expect(close(turned.crop, start.crop))
    }

    /// 표의 식이 맞으면 버튼을 눌러도 원본에서 보이는 부분은 그대로다. 각도가 있어도 같다.
    @Test(arguments: [0.0, 7.5, -30])
    func buttonsKeepTheVisiblePart(angle: Double) {
        let size = CGSize(width: 4000, height: 3000)
        for turns in 0..<4 {
            for flip in [false, true] {
                let start = edit(turns: turns, flip: flip, angle: angle, crop: crop)
                var flipped = start
                flipped.flipHorizontally()
                var turned = start
                turned.turnClockwise()
                #expect(sameRegion(start, flipped, in: size), "반전 turns \(turns) flip \(flip)")
                #expect(sameRegion(start, turned, in: size), "돌리기 turns \(turns) flip \(flip)")
            }
        }
    }

    @Test func savedTextDropsDefaultsAndRounds() {
        #expect(PhotoEdit().normalizedJSON == nil)
        #expect(edit(angle: 0.04).normalizedJSON == nil)
        #expect(edit(turns: 1, angle: -2.46).normalizedJSON == #"{"v":1,"turns":1,"angle":-2.5}"#)
        let thirds = edit(crop: .init(x: 1.0 / 3, y: 0, w: 2.0 / 3, h: 1))
        #expect(thirds.normalizedJSON == #"{"v":1,"crop":{"x":0.3333,"y":0,"w":0.6667,"h":1}}"#)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct CropGeometryTests {
    let frame = CGSize(width: 400, height: 300)

    @Test func ratioFitsTheLargestBoxAroundTheCenter() {
        let square = PhotoEdit.Crop.whole.fitting(aspect: 1, in: frame)
        let rect = square.rect(in: frame)
        #expect(abs(rect.width - 300) < 0.001 && abs(rect.height - 300) < 0.001)
        #expect(abs(rect.midX - 200) < 0.001 && abs(rect.midY - 150) < 0.001)
        #expect(CropRatio.original.aspect(in: frame) == 4.0 / 3)
        #expect(CropRatio.free.aspect(in: frame) == nil)
        #expect(CropRatio.fixed(16, 9).turned == .fixed(9, 16))
    }

    @Test func freeCornerStopsAtTheFrameAndTheMinimum() {
        let start = PhotoEdit.Crop.whole
        let grown = start.resized(.bottomRight, by: CGSize(width: 50, height: 50), aspect: nil, in: frame)
        #expect(close(grown, start))
        let shrunk = start.resized(.topLeft, by: CGSize(width: 1000, height: 1000), aspect: nil, in: frame)
        #expect(abs(shrunk.w - PhotoEdit.Crop.minimumSide) < 1e-9 && abs(shrunk.h - PhotoEdit.Crop.minimumSide) < 1e-9)
        #expect(abs(shrunk.x + shrunk.w - 1) < 1e-9 && abs(shrunk.y + shrunk.h - 1) < 1e-9)
    }

    @Test func lockedRatioKeepsItsShape() {
        let start = PhotoEdit.Crop.whole.fitting(aspect: 1, in: frame)
        for handle in CropHandle.all {
            let moved = start.resized(handle, by: CGSize(width: -40, height: 25), aspect: 1, in: frame)
            let rect = moved.rect(in: frame)
            #expect(abs(rect.width - rect.height) < 0.01, "\(handle.name)")
            #expect(rect.minX >= -0.001 && rect.minY >= -0.001 && rect.maxX <= 400.001 && rect.maxY <= 300.001, "\(handle.name)")
        }
    }

    /// 두 손가락으로 사진을 키우고 옮겨도 자르는 틀은 사진 밖으로 나가지 않는다.
    @Test func zoomAndMoveStayInsideThePhoto() {
        let area = CGRect(x: 0, y: 0, width: 390, height: 600)
        let placement = CropPlacement.fitting(.whole, frame: frame, in: area)
        let box = placement.screenRect(PhotoEdit.Crop.whole.rect(in: frame))
        let zoomed = placement.moved(zoom: 2, around: CGPoint(x: box.midX, y: box.midY), shift: .zero, keeping: box, frame: frame)
        let crop = zoomed.crop(for: box, frame: frame)
        #expect(abs(crop.w - 0.5) < 0.001 && abs(crop.h - 0.5) < 0.001)
        #expect(abs(crop.x - 0.25) < 0.001 && abs(crop.y - 0.25) < 0.001)

        let pushed = zoomed.moved(zoom: 1, around: .zero, shift: CGSize(width: 5000, height: -5000), keeping: box, frame: frame)
        let edge = pushed.crop(for: box, frame: frame)
        #expect(edge.x >= -0.0001 && edge.y >= -0.0001 && edge.x + edge.w <= 1.0001 && edge.y + edge.h <= 1.0001)

        let shrunk = placement.moved(zoom: 0.2, around: .zero, shift: .zero, keeping: box, frame: frame)
        let whole = shrunk.crop(for: box, frame: frame)
        #expect(whole.w <= 1.0001 && whole.h <= 1.0001)
    }

    @Test func rulerSnapsToZeroAndTenths() {
        #expect(EditRuler.Scale.angle.snapped(0.6) == 0)
        #expect(EditRuler.Scale.angle.snapped(-0.79) == 0)
        #expect(EditRuler.Scale.angle.snapped(2.46) == 2.5)
        #expect(EditRuler.Scale.angle.snapped(60) == 45)
        #expect(EditRuler.Scale.angle.snapped(-60) == -45)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PhotoEditSessionTests {
    let base: MockPhotoRepository

    init() throws { base = MockPhotoRepository(library: try .load()) }

    private func photo(_ id: Photo.ID, in repository: any PhotoRepository) async throws -> Photo {
        try await repository.photo(id: id)
    }

    /// 끝난 기준: 들어올 때의 id로만 저장한다. 그사이 다른 사진을 보고 있어도 들어온 사진만 바뀐다.
    @Test func savesOnlyThePhotoItOpenedWith() async throws {
        let editor = PhotoEditor(repository: base)
        let opened = try await photo("photo-02", in: base)
        let next = try await photo("photo-03", in: base)
        let session = try #require(PhotoEditSession(photo: opened, editor: editor))

        session.turn()
        #expect(await session.save())

        #expect(try await photo("photo-02", in: base).editJson == #"{"v":1,"turns":1}"#)
        #expect(try await photo("photo-03", in: base).editJson == next.editJson)
        #expect(editor.batchChanges.map(\.action) == [.edit(reverted: false)])
        #expect(editor.batchChanges.first?.fileNames.keys.sorted() == ["photo-02"])
    }

    @Test func nothingChangedSendsNothing() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .fail })
        let editor = PhotoEditor(repository: repository)
        let session = try #require(PhotoEditSession(photo: try await photo("photo-02", in: base), editor: editor))

        session.edit.angle = 0.04
        #expect(!session.hasChanges)
        #expect(await session.save())
        #expect(await repository.editCalls.count == 0)
    }

    /// 다른 기기가 그사이 고쳤다. 덮지 않고 묻고, "그래도 저장"은 새 변경 id로 서버의 지금 값을 본 값으로 보낸다.
    @Test func conflictAsksThenSavesAnywayWithNewId() async throws {
        let editor = PhotoEditor(repository: base)
        let session = try #require(PhotoEditSession(photo: try await photo("photo-02", in: base), editor: editor))
        let other = #"{"v":1,"flip":true}"#
        _ = try await base.saveEdit(other, of: "photo-02", seen: nil, changeId: PhotoChange.newId())

        session.turn()
        #expect(await !session.save())
        #expect(session.state == .conflict(current: other))
        // 고친 내용은 그대로다.
        #expect(session.edit.turns == 1)
        #expect(try await photo("photo-02", in: base).editJson == other)

        // 화면처럼 알림이 먼저 닫혀 상태가 편집 중으로 돌아간 뒤에 누른다.
        session.dismissMessage()
        #expect(await session.saveAnyway(over: other))
        #expect(try await photo("photo-02", in: base).editJson == #"{"v":1,"turns":1}"#)
        // 409로 실패한 것은 기록이 없고, 덮어쓴 것만 되돌리기 알림에 남는다.
        #expect(editor.batchChanges.count == 1)
    }

    /// 끝난 기준: 답을 못 받아 다시 저장하면 같은 변경 id로 보내 409가 나지 않고 한 번만 바뀐다.
    @Test func retryAfterNoAnswerReusesTheChangeId() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        let session = try #require(PhotoEditSession(photo: try await photo("photo-02", in: base), editor: editor))

        session.flip()
        #expect(await !session.save())
        guard case .failed = session.state else {
            Issue.record("실패로 알려야 한다: \(session.state)")
            return
        }
        // 서버에는 들어갔다. 같은 id가 아니면 if_edit_json(nil)이 서버 값과 달라 409가 난다.
        #expect(try await photo("photo-02", in: base).editJson == #"{"v":1,"flip":true}"#)

        session.dismissMessage()
        #expect(await session.save())
        #expect(session.state == .editing)
        #expect(editor.batchChanges.count == 1)
    }

    /// 원래대로는 화면 안에서만 바꾼다. 저장하면 편집이 지워지고, 되돌리기는 앞의 편집으로 돌린다.
    @Test func revertSavesNullAndUndoBringsTheEditBack() async throws {
        let editor = PhotoEditor(repository: base)
        let edited = try await photo("photo-07", in: base)
        let before = try #require(edited.editJson)
        let session = try #require(PhotoEditSession(photo: edited, editor: editor))

        session.revert()
        #expect(!session.isEdited && session.hasChanges)
        #expect(try await photo("photo-07", in: base).editJson == before)

        #expect(await session.save())
        #expect(try await photo("photo-07", in: base).editJson == nil)
        let change = try #require(editor.batchChanges.first)
        #expect(change.action == .edit(reverted: true))
        #expect(change.summary == "사진을 원래대로 되돌렸어요")

        // 캡슐 알림의 되돌리기와 같은 길로 돌린다. 원래대로 버튼이 있어 알림은 5초 뒤 사라지는 종류다.
        #expect(change.noticeKind == .edit && !NoticeLifetime.staysUntilClosed(change.noticeKind))
        #expect(await editor.runUndo(change.id, prompt: change.undoPrompt(in: editor)))
        #expect(try await photo("photo-07", in: base).editJson == before)
        #expect(editor.batchChanges.isEmpty && editor.undoFailures.isEmpty)
    }

    /// 편집을 되돌리지 못하면 알림이 사라져도 실패는 닫을 때까지 남는다.
    @Test func failedUndoOfAnEditStays() async throws {
        let repository = ScriptedRepository(base: base, undoStep: { _ in .fail })
        let editor = PhotoEditor(repository: repository)
        let session = try #require(PhotoEditSession(photo: try await photo("photo-02", in: base), editor: editor))
        session.turn()
        #expect(await session.save())
        let change = try #require(editor.batchChanges.last)

        #expect(await !editor.runUndo(change.id, prompt: change.undoPrompt(in: editor)))
        #expect(editor.undoFailures.map(\.id) == [change.id])
        #expect(try await photo("photo-02", in: base).editJson == #"{"v":1,"turns":1}"#)
    }

    @Test func unreadableEditCannotBeOpened() throws {
        var photo = try #require(MockLibrary.load().photos.first { $0.id == "photo-02" })
        photo.editJson = #"{"v":2,"mask":[]}"#
        #expect(!photo.canEdit)
        #expect(PhotoEditSession(photo: photo, editor: PhotoEditor(repository: base)) == nil)
        #expect(photo.editSummary == "새 버전 앱에서 고친 사진이에요")
    }

    @Test func summaryNamesWhatChanged() throws {
        var photo = try #require(MockLibrary.load().photos.first { $0.id == "photo-02" })
        #expect(photo.editSummary == nil)
        photo.editJson = #"{"v":1,"turns":1,"flip":true,"angle":-2.5,"crop":{"x":0.1,"y":0,"w":0.9,"h":1}}"#
        #expect(photo.editSummary == "90° 돌림, 좌우 반전, 기울기 -2.5°, 자름")
    }
}

/// HTTP로 보내는 본문과 서버의 거절을 읽는 것.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PhotoEditHTTPTests {
    /// 본 값이 없으면 `if_edit_json`을 빼지 않고 null로 보낸다. 빼면 서버가 비교하지 않고 덮는다.
    @Test func sendsTheSeenEditEvenWhenNull() async throws {
        let server = try WriteServer()
        let repository = makeRepository(host: FakeServer.start(server.handle))
        _ = try await repository.saveEdit(#"{"v":1,"turns":1}"#, of: "photo-02", seen: nil, changeId: PhotoChange.newId())

        let body = try #require(server.writeLog.first?.bodyData)
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.contains(#""if_edit_json":null"#))
        let item = try #require((server.writeLog.first?.json["photos"] as? [[String: Any]])?.first)
        #expect(item["id"] as? String == "photo-02")
        #expect((item["set"] as? [String: Any])?["edit_json"] as? String == #"{"v":1,"turns":1}"#)
    }

    @Test func conflictCarriesTheServerEdit() async throws {
        let server = try WriteServer()
        server.setMode { _, _ in
            .reply(409, #"{"error":"edit_conflict","photos":[{"id":"photo-02","edit_json":"{\"v\":1,\"flip\":true}"}]}"#)
        }
        let repository = makeRepository(host: FakeServer.start(server.handle))
        await #expect(throws: PhotoRepositoryError.editConflict("photo-02", current: #"{"v":1,"flip":true}"#)) {
            try await repository.saveEdit(nil, of: "photo-02", seen: "x", changeId: PhotoChange.newId())
        }
    }

    /// 옛 서버가 edit_json을 모르면 아무것도 바꾸지 않고, 서버를 올리라고 알리고, 고친 내용을 지우지 않는다.
    @Test func oldServerKeepsTheDraft() async throws {
        let server = try WriteServer()
        server.setMode { _, _ in
            .reply(400, #"{"error":"invalid_body","issues":[{"path":"photos.0.set","message":"Unrecognized key: \"edit_json\""},{"path":"photos.0","message":"Unrecognized key: \"if_edit_json\""}]}"#)
        }
        let host = FakeServer.start(server.handle)
        let editor = PhotoEditor(repository: makeRepository(host: host))
        let photo = try #require(server.photos.first { $0.id == "photo-02" })
        let session = try #require(PhotoEditSession(photo: photo, editor: editor))

        session.turn()
        #expect(await !session.save())
        #expect(session.state == .failed(PhotoEditSession.serverTooOld))
        #expect(session.edit.turns == 1 && session.hasChanges)
        #expect(server.photos.first { $0.id == "photo-02" }?.editJson == nil)
        #expect(editor.batchChanges.isEmpty)
        // 거절한 요청은 다시 보낼 목록에 남기지 않는다.
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: pendingStore(host: host).directory.path())) ?? []).isEmpty)
    }

    /// 다른 400은 서버를 올리라고 하지 않는다.
    @Test func otherBadRequestIsNotAnOldServer() async throws {
        let server = try WriteServer()
        server.setMode { _, _ in .reply(400, #"{"error":"invalid_body","issues":[{"path":"photos.0.id","message":"Required"}]}"#) }
        let repository = makeRepository(host: FakeServer.start(server.handle))
        await #expect(throws: PhotoRepositoryError.invalidRequest) {
            try await repository.saveEdit(nil, of: "photo-02", seen: nil, changeId: PhotoChange.newId())
        }
    }
}

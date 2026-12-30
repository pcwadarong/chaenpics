import Foundation
import Testing
@testable import Chaenpics

/// 정리 탭 "날짜 추천". 목데이터에 짐작한 사진과 확실한 사진을 더해 계산, 고르기, 날짜 맞추기, 되돌리기, 다시 추천 안 함을 지난다.
/// 날짜가 걸려 있어 `TEST_RUNNER_TZ=UTC`로도 돌린다. 장소는 공공 건물의 좌표이고, 목데이터의 사진과 멀리 떨어진 곳을 쓴다.
@MainActor
struct DateSuggestionCleanupTests {
    /// 시드니 오페라 하우스와 토론토 CN 타워, 리우데자네이루 마라카낭 경기장.
    static let sydney = Coordinate(lat: -33.8568, lng: 151.2153)
    static let toronto = Coordinate(lat: 43.6426, lng: -79.3871)
    static let rio = Coordinate(lat: -22.9122, lng: -43.2302)

    private let library: MockLibrary
    private let defaults: UserDefaults

    /// g1은 시드니에서 찍은 c1(10일째)과, g2는 토론토에서 찍은 c2(200일째)와 장소가 같다. g3은 근거가 없다.
    /// g1은 찍은 곳 시각으로 밤 11시 30분이라, 날을 옮길 때 기기 시간대로 계산하면 하루가 밀린다.
    init() throws {
        var library = try MockLibrary.load()
        library.photos += [
            Self.photo("c1", day: 10, hour: 0.5, at: Self.sydney, origin: .exif),
            Self.photo("c2", day: 200, at: Self.toronto, origin: .exif),
            Self.photo("g1", day: 500, hour: 23.5, at: Self.sydney, origin: .guessed),
            Self.photo("g2", day: 520, at: Self.toronto, origin: .guessed),
            Self.photo("g3", day: 530, at: Self.rio, origin: .guessed),
        ]
        self.library = library
        defaults = try #require(UserDefaults(suiteName: "date-cleanup-\(UUID().uuidString)"))
    }

    static func photo(_ id: String, day: Int, hour: Double = 12, at place: Coordinate, origin: DateSuggesterTests.Origin) -> Photo {
        var photo = DateSuggesterTests.photo(id, day: day, hour: hour, at: place, origin: origin)
        photo.folderId = "folder-inbox"
        return photo
    }

    private func model(_ repository: MockPhotoRepository, editor: PhotoEditor) async -> CleanupModel {
        let model = CleanupModel(repository: repository, editor: editor, dismissals: DateSuggestionDismissals(defaults: defaults))
        await model.loader.load()
        await model.scanDates(ledger: nil)
        return model
    }

    private func photos(_ repository: MockPhotoRepository) async throws -> [Photo.ID: Photo] {
        Dictionary(uniqueKeysWithValues: try await repository.allPhotos().map { ($0.id, $0) })
    }

    private func item(_ id: Photo.ID, in model: CleanupModel) throws -> CleanupItem {
        try #require(model.items(.dateSuggestion).first { $0.id.targetId == id })
    }

    /// 찍은 곳 시계로 읽은 날과 시각. "2025-05-15 23:30"
    private func localClock(_ photo: Photo) -> String {
        "\(photo.localDay(of: photo.takenAt)) \(photo.localClock.gmtClock)"
    }

    @Test("계산을 마쳤을 때, 날짜를 짐작했고 추천이 있는 사진만 근거 사진과 함께 날짜 추천에 나와야 한다")
    func listsSuggestedPhotos() async throws {
        let repository = MockPhotoRepository(library: library)
        let model = await model(repository, editor: PhotoEditor(repository: repository))
        let ids = Set(model.items(.dateSuggestion).map(\.id.targetId))
        #expect(ids.isSuperset(of: ["g1", "g2"]))
        #expect(!ids.contains("g3") && !ids.contains("c1"), "근거가 없거나 날짜가 확실한 사진은 나오지 않는다")
        let g1 = try item("g1", in: model)
        #expect(g1.dateSuggestions.map(\.evidence.id) == ["c1"] && g1.dateSuggestions[0].reasons == [.place])
        #expect(g1.bytes == 0 && model.totalBytes == CleanupContents.totalBytes(of: CleanupKind.allCases.flatMap(model.items)),
                "날짜 추천은 아낄 용량에 더하지 않는다")
        #expect(CleanupModel.visibleKinds(model.itemsByKind).contains(.dateSuggestion))
    }

    @Test("추천이 하나도 없을 때, 날짜 추천 분류는 보이지 않아야 한다")
    func hidesKindWithoutSuggestions() async throws {
        var library = library
        library.photos.removeAll { ["c1", "c2"].contains($0.id) }
        // 목데이터의 필름 스캔(photo-60)은 사람으로 추천을 받는다. 그 사진도 날짜를 고친 것으로 둔다.
        library.photos = library.photos.map { photo in
            var photo = photo
            if photo.dateCertainty == .guessed { photo.takenAtOverride = photo.takenAtOriginal.addingTimeInterval(60) }
            return photo
        }
        let repository = MockPhotoRepository(library: library)
        let model = await model(repository, editor: PhotoEditor(repository: repository))
        #expect(model.items(.dateSuggestion).isEmpty)
        #expect(!CleanupModel.visibleKinds(model.itemsByKind).contains(.dateSuggestion))
    }

    @Test("고른 사진의 날짜를 맞출 때, 그 사진만 자기 추천의 날로 바뀌고 시각은 그대로이며 다른 사진은 그대로여야 한다")
    func setsOnlyPickedPhotos() async throws {
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let model = await model(repository, editor: editor)
        let before = try await photos(repository)
        let items = model.items(.dateSuggestion)
        var selection = CleanupSelection()
        for id in ["g1", "g2"] { selection.toggle(id, of: try item(id, in: model)) }
        let target = try #require(selection.dateTarget(in: items, choices: [:]))
        #expect(Set(target.photos.map(\.id)) == ["g1", "g2"] && target.changingIds == ["g1", "g2"])

        editor.batchSender.send(BatchForm(target: target, editor: editor))
        await editor.batchSender.untilIdle()
        let after = try await photos(repository)
        let (g1, g2) = (try #require(after["g1"]), try #require(after["g2"]))
        #expect(g1.localDay(of: g1.takenAt) == before["c1"]!.localDay(of: before["c1"]!.takenAt))
        #expect(g2.localDay(of: g2.takenAt) == before["c2"]!.localDay(of: before["c2"]!.takenAt))
        #expect(g1.localClock.gmtClock == "23:30" && g2.localClock.gmtClock == "12:00", "시각은 사진마다 그대로다")
        #expect(g1.takenAtOriginal == before["g1"]!.takenAtOriginal, "원래 날짜는 건드리지 않는다")
        for (id, photo) in before where !["g1", "g2"].contains(id) {
            #expect(after[id] == photo, "\(id)는 바뀌지 않아야 한다")
        }
        #expect(editor.batchChanges.last?.count == 2)

        model.loader.applySavedEdits()
        #expect(model.items(.dateSuggestion).allSatisfy { !["g1", "g2"].contains($0.id.targetId) }, "날짜를 고친 사진은 빠진다")
    }

    @Test("날짜 맞추기를 되돌릴 때, 사진마다 고친 날짜가 없던 원래 값으로 돌아가야 한다")
    func undoRestoresEachPhoto() async throws {
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let model = await model(repository, editor: editor)
        let before = try await photos(repository)
        var selection = CleanupSelection()
        for id in ["g1", "g2"] { selection.toggle(id, of: try item(id, in: model)) }
        let target = try #require(selection.dateTarget(in: model.items(.dateSuggestion), choices: [:]))
        editor.batchSender.send(BatchForm(target: target, editor: editor))
        await editor.batchSender.untilIdle()
        let change = try #require(editor.batchChanges.last)
        #expect(change.summary == "사진 2장을 추천한 날로 바꿨어요")

        try await editor.undo(change)
        let after = try await photos(repository)
        for id in ["g1", "g2"] {
            #expect(after[id]?.takenAtOverride == nil && after[id]?.takenAt == before[id]?.takenAt)
            #expect(after[id]?.dateCertainty == .guessed)
        }
        model.loader.applySavedEdits()
        await model.scanDates(ledger: nil)
        #expect(Set(model.items(.dateSuggestion).map(\.id.targetId)).isSuperset(of: ["g1", "g2"]), "되돌리면 다시 추천된다")
    }

    @Test("계산한 뒤 다른 곳에서 날짜를 고치거나 지운 사진일 때, 목록에서 빠지고 맞추기에서도 덮지 않아야 한다")
    func dropsPhotosChangedElsewhere() async throws {
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let model = await model(repository, editor: editor)
        var selection = CleanupSelection()
        for id in ["g1", "g2"] { selection.toggle(id, of: try item(id, in: model)) }
        let stale = try #require(selection.dateTarget(in: model.items(.dateSuggestion), choices: [:]))

        // 사진 정보에서 g1의 날짜를 고치고, g2는 휴지통으로 보낸다.
        let g1 = try #require(try await photos(repository)["g1"])
        let picked = DateSuggesterTests.taken(day: 700)
        try await editor.apply(BatchTarget(action: .day(picked), photos: [g1]), changeId: "elsewhere-day")
        try await editor.apply(BatchTarget(action: .trash, photos: [try #require(try await photos(repository)["g2"])]), changeId: "elsewhere-trash")
        model.loader.applySavedEdits()
        let ids = model.items(.dateSuggestion).map(\.id.targetId)
        #expect(!ids.contains("g1") && !ids.contains("g2"))

        // 고치기 전에 만든 대상을 보내도 서버에 다시 물어 멈춘다. 고친 날짜와 휴지통은 그대로다.
        let form = BatchForm(target: stale, editor: editor)
        #expect(await form.save() == false)
        let after = try await photos(repository)
        #expect(after["g1"]?.takenAt == g1.takenAt.addingTimeInterval(Double(200) * 86_400))
        #expect(after["g2"] == nil)
    }

    @Test("다시 추천 안 함으로 할 때, 서버에 보내지 않고 이 폰에만 남겨 목록에서 빼고 되돌릴 수 있어야 한다")
    func dismissesOnPhone() async throws {
        let repository = MockPhotoRepository(library: library)
        let model = await model(repository, editor: PhotoEditor(repository: repository))
        let id = try item("g1", in: model).id
        await model.setDismissed(true, [id])
        #expect(model.failureMessage == nil)
        #expect(try await repository.dismissedCleanupItems().isEmpty, "서버에는 보내지 않는다")
        #expect(DateSuggestionDismissals(defaults: defaults).items.map(\.id) == [id])
        await model.loader.load()
        #expect(!model.items(.dateSuggestion).contains { $0.id == id })
        #expect(model.dismissedItems.map(\.id).contains(id))

        model.undoDismissal()
        for _ in 0..<50 where !DateSuggestionDismissals(defaults: defaults).items.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        await model.loader.load()
        #expect(DateSuggestionDismissals(defaults: defaults).items.isEmpty)
        #expect(model.items(.dateSuggestion).contains { $0.id == id })
    }

    @Test("40줄을 한 번에 다시 추천 안 함으로 하고 되돌릴 때, 모두 저장되고 모두 돌아와야 한다")
    func dismissesManyAtOnce() async throws {
        // 줄마다 따로 떨어진 곳에서 확실한 사진 한 장과 짐작한 사진 한 장을 찍어 40줄을 만든다.
        var library = library
        for index in 0..<40 {
            let place = Coordinate(lat: 60 + Double(index) * 0.1, lng: 10)
            library.photos += [
                Self.photo("tc\(index)", day: 50 + index * 7, at: place, origin: .exif),
                Self.photo("tg\(index)", day: 900, at: place, origin: .guessed),
            ]
        }
        let repository = MockPhotoRepository(library: library)
        let model = await model(repository, editor: PhotoEditor(repository: repository))
        let ids = model.items(.dateSuggestion).filter { $0.id.targetId.hasPrefix("tg") }.map(\.id)
        #expect(ids.count == 40)

        await model.setDismissed(true, ids)
        #expect(Set(DateSuggestionDismissals(defaults: defaults).items.map(\.id)) == Set(ids), "한 장도 덮이지 않고 모두 남는다")
        await model.loader.load()
        #expect(!model.items(.dateSuggestion).contains { $0.id.targetId.hasPrefix("tg") })

        model.undoDismissal()
        for _ in 0..<100 where !DateSuggestionDismissals(defaults: defaults).items.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(DateSuggestionDismissals(defaults: defaults).items.isEmpty, "되돌리기도 모두 지운다")
        await model.loader.load()
        #expect(model.items(.dateSuggestion).count { $0.id.targetId.hasPrefix("tg") } == 40)
    }

    @Test("다른 추천을 고를 때, 날짜 맞추기는 고른 추천의 날을 넣어야 한다")
    func usesChosenSuggestion() throws {
        let photo = Self.photo("g", day: 500, hour: 23.5, at: Self.sydney, origin: .guessed)
        let first = DateSuggestion(evidence: Self.photo("e1", day: 10, at: Self.sydney, origin: .exif), reasons: [.place], score: 2)
        let second = DateSuggestion(evidence: Self.photo("e2", day: 40, at: Self.sydney, origin: .exif), reasons: [.place], score: 1)
        let item = CleanupItem(
            id: .init(kind: .dateSuggestion, targetId: "g"), photos: [photo], keptPhoto: nil, dateSuggestions: [first, second]
        )
        var selection = CleanupSelection()
        selection.toggle("g", of: item)
        let chosen = try #require(selection.dateTarget(in: [item], choices: [item.id: "e2"]))
        #expect(chosen.action == .days(["g": second.evidence.localClock]))
        #expect(selection.dateTarget(in: [item], choices: [:])?.action == .days(["g": first.evidence.localClock]))
        // 고른 근거가 다시 계산해 없어졌으면 첫 추천이다.
        #expect(selection.dateTarget(in: [item], choices: [item.id: "gone"])?.action == .days(["g": first.evidence.localClock]))
    }

    // MARK: 계산을 다시 쓰는지

    @Test("사진, 태그, 얼굴이 그대로일 때, 다시 계산하지 않고 파일에 남긴 결과를 앱을 다시 켜도 써야 한다")
    func reusesSavedResults() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "date-scan-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let input = DateSuggestionScan.Input(photos: library.photos, photoTags: library.photoTags, faces: library.faces, peopleTags: people)
        let scan = DateSuggestionScan(cacheFile: file)
        var shown: [Photo.ID: [DateSuggestion]] = [:]
        await scan.run(input, ledger: nil) { shown = $0 }
        let targetCount = library.photos.bundleGroups.count { $0.allSatisfy { $0.dateCertainty == .guessed } }
        #expect(scan.comparedCount == targetCount && shown["g1"]?.first?.evidence.id == "c1")

        await scan.run(input, ledger: nil) { shown = $0 }
        #expect(scan.comparedCount == targetCount, "바뀐 것이 없으면 견주지 않는다")

        // 파일 쓰기는 뒤에서 한다.
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: file.path()) { try await Task.sleep(for: .milliseconds(20)) }
        let reopened = DateSuggestionScan(cacheFile: file)
        var reread: [Photo.ID: [DateSuggestion]] = [:]
        await reopened.run(input, ledger: nil) { reread = $0 }
        #expect(reopened.comparedCount == 0 && reread == shown)
    }

    @Test("짐작한 사진 하나만 바뀌면 그 사진만, 근거 사진이 바뀌면 모두 다시 견줘야 한다")
    func recomparesOnlyWhatChanged() async throws {
        let scan = DateSuggestionScan(cacheFile: nil)
        let input = { (photos: [Photo]) in
            DateSuggestionScan.Input(photos: photos, photoTags: library.photoTags, faces: library.faces, peopleTags: people)
        }
        await scan.run(input(library.photos), ledger: nil) { _ in }
        let first = scan.comparedCount

        let moved = library.photos.map { $0.id == "g3" ? Self.photo("g3", day: 530, at: Self.toronto, origin: .guessed) : $0 }
        var shown: [Photo.ID: [DateSuggestion]] = [:]
        await scan.run(input(moved), ledger: nil) { shown = $0 }
        #expect(scan.comparedCount == first + 1)
        #expect(shown["g3"]?.first?.evidence.id == "c2", "장소가 바뀐 사진은 새 장소로 추천한다")

        let newEvidence = moved + [Self.photo("c3", day: 300, at: Self.rio, origin: .exif)]
        await scan.run(input(newEvidence), ledger: nil) { _ in }
        #expect(scan.comparedCount == first * 2 + 1)
    }

    @Test("짐작한 사진에 사람 태그나 얼굴 이름을 붙였다 뗄 때, 추천이 그에 맞게 생기고 없어져야 한다")
    func followsTargetPeople() async throws {
        // 리우의 g3은 근거가 없다. 그 사람이 나온 확실한 사진(c4)은 다른 곳에서 하루만 찍었다.
        let person = "tag-date-test"
        let photos = library.photos + [Self.photo("c4", day: 300, at: Self.toronto, origin: .exif)]
        let base = library.photoTags + [PhotoTag(photoId: "c4", tagId: person)]
        let input = { (tags: [PhotoTag], faces: [Face]) in
            DateSuggestionScan.Input(photos: photos, photoTags: tags, faces: library.faces + faces, peopleTags: people.union([person]))
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "date-scan-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let scan = DateSuggestionScan(cacheFile: file)
        var shown: [Photo.ID: [DateSuggestion]] = [:]
        await scan.run(input(base, []), ledger: nil) { shown = $0 }
        #expect(shown["g3"] == nil)

        await scan.run(input(base + [PhotoTag(photoId: "g3", tagId: person)], []), ledger: nil) { shown = $0 }
        #expect(shown["g3"]?.map(\.evidence.id) == ["c4"], "태그를 붙이면 그 사람으로 추천한다")

        // 떼면 옛 추천을 한 번도 내보내지 않는다.
        var everShown = false
        await scan.run(input(base, []), ledger: nil) { found in
            shown = found
            if found["g3"] != nil { everShown = true }
        }
        #expect(!everShown && shown["g3"] == nil, "태그를 떼면 옛 추천이 남지 않는다")

        let named = Face(id: "face-g3", photoId: "g3", tagId: person, embedding: nil)
        await scan.run(input(base, [named]), ledger: nil) { shown = $0 }
        #expect(shown["g3"]?.map(\.evidence.id) == ["c4"], "얼굴에 이름을 붙여도 그 사람으로 추천한다")

        var unnamed = named
        unnamed.tagId = nil
        await scan.run(input(base, [unnamed]), ledger: nil) { shown = $0 }
        #expect(shown["g3"] == nil, "얼굴에서 이름을 떼면 추천이 없어진다")

        // 파일에도 옛 추천이 남지 않는다.
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: file.path()) { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(200))
        var reread: [Photo.ID: [DateSuggestion]] = [:]
        await DateSuggestionScan(cacheFile: file).run(input(base, [unnamed]), ledger: nil) { reread = $0 }
        #expect(reread["g3"] == nil)
    }

    @Test("계산을 멈췄을 때, 끝낸 사진의 결과는 남고 다음에는 남은 사진만 견줘야 한다")
    func resumesAfterCancel() async throws {
        // 짐작한 사진을 묶음 하나보다 많게 늘린다.
        var photos = library.photos
        photos += (0..<(DateSuggestionScan.chunkSize * 3)).map { Self.photo("extra-\($0)", day: 600 + $0, at: Self.rio, origin: .guessed) }
        let input = DateSuggestionScan.Input(photos: photos, photoTags: library.photoTags, faces: library.faces, peopleTags: people)
        let total = photos.bundleGroups.count { $0.allSatisfy { $0.dateCertainty == .guessed } }
        let scan = DateSuggestionScan(cacheFile: nil)
        // 저장한 결과를 한 번, 첫 묶음을 견준 뒤 또 한 번 내보낸다. 두 번째에 정리 탭을 떠난 것처럼 멈춘다.
        let task = Task {
            var published = 0
            await scan.run(input, ledger: nil) { _ in
                published += 1
                if published == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await task.value
        let stopped = scan.comparedCount
        #expect(stopped == DateSuggestionScan.chunkSize && stopped < total)
        await scan.run(input, ledger: nil) { _ in }
        #expect(scan.comparedCount == total, "멈추기 전에 견준 사진은 다시 견주지 않는다")
    }

    private var people: Set<Chaenpics.Tag.ID> {
        Set(library.tags.filter { $0.kind == .person || $0.kind == .pet }.map(\.id))
    }
}

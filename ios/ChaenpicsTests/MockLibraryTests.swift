import Foundation
import Testing
@testable import Chaenpics

/// 뒤 화면들이 기대하는 경우가 `library.json`에 남아 있는지 지킨다.
struct MockLibraryTests {
    private let library: MockLibrary

    init() throws {
        library = try .load()
    }

    @Test("목데이터를 읽었을 때, 사진 60장은 모두 있는 폴더 하나를 가리켜야 한다")
    func photosPointToExistingFolder() {
        let folderIds = Set(library.folders.map(\.id))

        #expect(library.photos.count == 60)
        #expect(Set(library.photos.map(\.id)).count == 60)
        #expect(library.photos.filter { !folderIds.contains($0.folderId) }.isEmpty)
    }

    @Test("목데이터를 읽었을 때, 사진과 태그를 가리키는 id는 모두 실제로 있어야 한다")
    func referencesExist() {
        let photoIds = Set(library.photos.map(\.id))
        let tagIds = Set(library.tags.map(\.id))
        let groupIds = Set(library.similarGroups.map(\.id))
        let referencedPhotoIds = library.folders.compactMap(\.coverPhotoId)
            + library.photoTags.map(\.photoId)
            + library.memos.filter { $0.targetKind == .photo }.map(\.targetId)
            + library.links.map(\.photoId)
            + library.similarGroups.map(\.coverPhotoId)
            + library.similarMembers.map(\.photoId)
            + library.faces.map(\.photoId)

        #expect(Set(referencedPhotoIds).isSubset(of: photoIds))
        #expect(Set(library.photoTags.map(\.tagId) + library.faces.compactMap(\.tagId)).isSubset(of: tagIds))
        #expect(Set(library.similarMembers.map(\.groupId)).isSubset(of: groupIds))
        #expect(Set(library.photoTags).count == library.photoTags.count)
    }

    @Test("목데이터를 읽었을 때, 원본 키는 서로 다른 내용 해시로 정해지고 썸네일 키는 겹치지 않아야 한다")
    func storageKeysAreUnique() {
        #expect(Set(library.photos.map(\.sha256)).count == library.photos.count)
        #expect(library.photos.allSatisfy { $0.r2Key.hasPrefix("originals/\($0.sha256).") })
        #expect(Set(library.photos.flatMap { [$0.thumbSmKey, $0.thumbLgKey] }).count == library.photos.count * 2)
    }

    @Test("목데이터를 읽었을 때, 사진에는 사람, 반려동물, 세 태그 그룹이 모두 붙어 있어야 한다")
    func hasEveryTagKind() {
        let usedTagIds = Set(library.photoTags.map(\.tagId))
        let usedTags = library.tags.filter { usedTagIds.contains($0.id) }
        let tagsPerPhoto = Dictionary(grouping: library.photoTags, by: \.photoId)

        #expect(Set(usedTags.map(\.kind)) == [.person, .pet, .topic, .occasion, .mood])
        #expect(Set(usedTags.map(\.status)) == [.fixed, .temporary])
        #expect(tagsPerPhoto.values.contains { $0.count >= 2 })
    }

    @Test("목데이터를 읽었을 때, 사진 메모와 날짜 메모, 내 앱 링크와 일반 링크가 있어야 한다")
    func hasMemosAndLinks() {
        #expect(Set(library.memos.map(\.targetKind)) == [.photo, .day])
        #expect(library.memos.allSatisfy { !$0.body.isEmpty })
        #expect(library.links.contains { $0.app == "stockroll" })
        #expect(library.links.contains { $0.app == nil })
    }

    @Test("목데이터를 읽었을 때, 모든 종류의 사진과 즐겨찾기가 있어야 한다")
    func hasEveryPhotoKind() {
        let kinds = Set(library.photos.map(\.kind))

        #expect(kinds == [.photo, .video, .live, .screenshot, .screenRecording, .filmScan])
        #expect(library.photos.contains { $0.favorite })
        #expect(library.photos.contains { !$0.favorite })
    }

    @Test("동영상과 화면 녹화일 때만, 사진은 길이를 가져야 한다")
    func onlyVideosHaveDuration() {
        for photo in library.photos {
            let isVideo = [.video, .screenRecording].contains(photo.kind)
            #expect((photo.durationMs != nil) == isVideo, "\(photo.id)")
        }
    }

    @Test("필름 스캔일 때만, 사진은 필름 종류와 롤 번호를 가져야 한다")
    func onlyFilmScansHaveFilmInfo() {
        for photo in library.photos {
            #expect((photo.filmStock != nil) == (photo.kind == .filmScan), "\(photo.id)")
            #expect((photo.rollNo != nil) == (photo.kind == .filmScan), "\(photo.id)")
        }
        #expect(Set(library.photos.compactMap(\.rollNo)) == ["06", "07"])
    }

    /// 선택 필드는 JSON 키가 틀려도 에러 없이 nil이 된다. 값이 있어야 할 사진을 정해 두고 확인한다.
    @Test("목데이터를 읽었을 때, 사진 앱에서 온 사진은 에셋 id를, 카메라로 찍은 사진은 EXIF 원문을 가져야 한다")
    func hasSourceMetadata() {
        for photo in library.photos {
            #expect((photo.sourceAssetId != nil) == (photo.source == .photoLibrary), "\(photo.id)")
            #expect((photo.exifJson != nil) == [.photo, .live, .video].contains(photo.kind), "\(photo.id)")
        }
    }

    @Test("목데이터를 읽었을 때, 파일 이름의 확장자는 원본 키와 같아야 한다")
    func fileNamesMatchOriginals() {
        for photo in library.photos {
            let fileExtension = URL(filePath: photo.fileName).pathExtension.lowercased()
            #expect(!fileExtension.isEmpty, "\(photo.id)")
            #expect(photo.r2Key.hasSuffix(".\(fileExtension)"), "\(photo.id)")
        }
    }

    @Test("목데이터를 읽었을 때, 묶음 하나는 같은 폴더의 사진을 모으고 대표 사진은 남길 한 장이어야 한다")
    func hasOneStack() throws {
        #expect(library.similarGroups.count == 1)
        let group = try #require(library.similarGroups.first)
        let members = library.similarMembers.filter { $0.groupId == group.id }
        let photos = library.photos.filter { photo in members.contains { $0.photoId == photo.id } }

        #expect(group.stacked)
        #expect(photos.count == 5)
        #expect(Set(photos.map(\.folderId)).count == 1)
        #expect(members.filter(\.keep).map(\.photoId) == [group.coverPhotoId])
    }

    @Test("목데이터를 읽었을 때, 위치 있는 사진, 없는 사진, 위치를 바꾼 사진이 있어야 한다")
    func hasEveryLocationCase() throws {
        #expect(library.photos.contains { $0.location == nil && $0.kind == .photo })
        #expect(library.photos.contains { $0.lat != nil && $0.lng != nil })

        let overridden = try #require(library.photos.first { $0.locationOverride != nil })
        #expect(overridden.location == overridden.locationOverride)
    }

    @Test("목데이터를 읽었을 때, 위도와 경도는 함께 있거나 함께 없고, 장소 이름이 있으면 위치도 있어야 한다")
    func locationFieldsComeTogether() {
        for photo in library.photos {
            #expect((photo.lat == nil) == (photo.lng == nil), "\(photo.id)")
            #expect(photo.placeName == nil || photo.location != nil, "\(photo.id)")
            #expect(photo.placeDetail == nil || photo.location != nil, "\(photo.id)")
        }
        #expect(library.photos.contains { $0.location != nil && $0.placeName == nil && $0.placeDetail == nil })
    }

    @Test("목데이터를 읽었을 때, 짧은 장소 이름과 지도에 쓰는 긴 이름을 따로 읽어야 한다")
    func readsShortAndLongPlaceNames() throws {
        let photo = try #require(library.photos.first { $0.id == "photo-29" })
        #expect(photo.placeName == "애월")
        #expect(photo.placeDetail == "애월읍 · 제주")
    }

    @Test("날짜를 바꾼 사진일 때, 찍은 시각은 바꾼 값이고 원래 파일 날짜는 남아 있어야 한다")
    func overriddenDateWinsAndOriginalStays() throws {
        let photo = try #require(library.photos.first { $0.id == "photo-40" })

        #expect(photo.localDay(of: photo.takenAt) == "2026-10-02")
        #expect(photo.localDay(of: photo.takenAtOriginal) == "2026-11-20")
    }

    @Test("날짜를 바꾸지 않은 사진일 때, 찍은 시각은 원래 파일 날짜여야 한다")
    func originalDateIsUsedWithoutOverride() throws {
        let photo = try #require(library.photos.first { $0.id == "photo-01" })

        #expect(photo.takenAtOverride == nil)
        #expect(photo.takenAt == photo.takenAtOriginal)
    }

    @Test("기기 시간대와 상관없이, 자정 근처 사진도 찍은 곳의 날짜로 나와야 한다", arguments: [
        ("folder-jeju-day1", "2026-10-02"),
        ("folder-jeju-day2", "2026-10-03"),
    ])
    func dayFoldersMatchLocalDay(folderId: String, day: String) {
        let photos = library.photos.filter { $0.folderId == folderId }

        #expect(Set(photos.map { $0.localDay(of: $0.takenAt) }) == [day])
    }

    @Test("해외에서 찍은 사진일 때, 날짜는 한국이 아니라 찍은 곳 기준이어야 한다")
    func overseasPhotoUsesItsOwnOffset() throws {
        let photo = try #require(library.photos.first { $0.tzOffset != 540 })

        #expect(photo.localDay(of: photo.takenAt) == "2026-05-14")
    }

    /// `TEST_RUNNER_TZ`가 시뮬레이터 안까지 전달되지 않으면 이 테스트가 skipped로 나온다.
    /// 그때는 나머지 테스트가 통과해도 그 시간대에서 돌린 것이 아니다.
    @Test(
        "TZ를 정해 돌렸을 때, 테스트 프로세스의 시간대는 그 값이어야 한다",
        .enabled(if: ProcessInfo.processInfo.environment["TZ"] != nil)
    )
    func testProcessUsesRequestedTimeZone() throws {
        let identifier = try #require(ProcessInfo.processInfo.environment["TZ"])
        let expected = try #require(TimeZone(identifier: identifier))
        #expect(TimeZone.current.secondsFromGMT() == expected.secondsFromGMT())
    }
}

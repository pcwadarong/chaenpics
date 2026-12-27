import AVFoundation
import Foundation
import Testing
@testable import Chaenpics

/// 동영상 길이와 화면 자르기(docs/PHOTO_EDIT.md 7절 조각 8). 영상은 테스트가 직접 그린 무늬 영상이다.

// MARK: - 길이 범위

@Suite struct VideoTrimTests {
    @Test func limitIsTheShorterOfServerAndFile() throws {
        #expect(try #require(VideoTrim(fileMs: 10_040, serverMs: 10_000, saved: nil)).limitMs == 10_000)
        #expect(try #require(VideoTrim(fileMs: 9_960, serverMs: 10_000, saved: nil)).limitMs == 9_960)
        #expect(VideoTrim(fileMs: 10_000, serverMs: nil, saved: nil) == nil, "서버에 길이가 없으면 서버가 모든 trim을 409로 막는다")
        #expect(VideoTrim(fileMs: 900, serverMs: 900, saved: nil) == nil, "1초보다 짧으면 자를 수 없다")
    }

    /// 끝난 기준: 서버의 duration_ms와 파일의 실제 길이가 조금 달라도 409 `trim_out_of_range`가 나지 않는다.
    @Test func endNeverPassesTheServerLengthWhenTheFileIsLonger() throws {
        var trim = try #require(VideoTrim(fileMs: 10_040, serverMs: 10_000, saved: nil))
        trim.moveStart(to: 2_000)
        trim.moveEnd(to: 10_040)
        #expect(trim.trim == PhotoEdit.Trim(startMs: 2_000, endMs: 10_000))
        trim.moveStart(to: 0)
        #expect(trim.trim == nil, "끝까지 고른 전체는 키를 빼고 보낸다")
    }

    @Test func endStopsAtTheFileWhenTheFileIsShorter() throws {
        var trim = try #require(VideoTrim(fileMs: 9_960, serverMs: 10_000, saved: nil))
        trim.moveStart(to: 500)
        trim.moveEnd(to: 99_999)
        #expect(trim.trim == PhotoEdit.Trim(startMs: 500, endMs: 9_960))
        trim.moveStart(to: 0)
        #expect(trim.isWhole && trim.trim == nil)
    }

    @Test func handlesKeepOneSecondApart() throws {
        var trim = try #require(VideoTrim(fileMs: 5_000, serverMs: 5_000, saved: nil))
        trim.moveEnd(to: 3_000)
        trim.moveStart(to: 2_800)
        #expect((trim.startMs, trim.endMs) == (2_000, 3_000))
        trim.moveEnd(to: 0)
        #expect((trim.startMs, trim.endMs) == (2_000, 3_000))
        trim.moveStart(to: -500)
        #expect(trim.startMs == 0)
        #expect(trim.trim.map { $0.lengthMs >= VideoTrim.minimumMs } == true)
    }

    @Test func savedTrimLongerThanTheFileIsShownInsideIt() throws {
        let trim = try #require(VideoTrim(fileMs: 9_000, serverMs: 10_000, saved: PhotoEdit.Trim(startMs: 8_500, endMs: 10_000)))
        #expect((trim.startMs, trim.endMs) == (8_000, 9_000))
    }

    @Test func savedJsonKeepsTrimAndNormalizes() {
        var edit = PhotoEdit()
        edit.trim = PhotoEdit.Trim(startMs: 1_200, endMs: 9_000)
        edit.turns = 1
        #expect(edit.normalizedJSON == #"{"v":1,"turns":1,"trim":{"start_ms":1200,"end_ms":9000}}"#)
        #expect(PhotoEdit.read(edit.normalizedJSON) == .edited(edit))
    }
}

// MARK: - 사진 정보와 목록

@Suite struct VideoEditPhotoTests {
    private func video(_ json: String?, kind: Photo.Kind = .video) -> Photo {
        var photo = Photo.exported("video-1", fileExtension: "mov", mime: "video/quicktime", kind: kind, durationMs: 15_000)
        photo.editJson = json
        return photo
    }

    @Test func videosAndScreenRecordingsOpenTheEditor() {
        #expect(video(nil).canEdit && video(nil).editsAsVideo)
        #expect(video(nil, kind: .screenRecording).canEdit && video(nil, kind: .screenRecording).editsAsVideo)
        #expect(!Photo.exported("p", kind: .photo).editsAsVideo)
        #expect(!video(#"{"v":2}"#).canEdit, "앱이 모르는 편집은 덮지 않는다")
    }

    /// 끝난 기준: 목록의 길이 표시는 자른 길이다.
    @Test func badgeAndSpokenLengthFollowTheTrim() {
        let trimmed = video(#"{"v":1,"trim":{"start_ms":3000,"end_ms":12000}}"#)
        #expect(trimmed.badgeText == "0:09")
        #expect(trimmed.shownDuration == .seconds(9))
        #expect(trimmed.duration == .seconds(15), "내보내기 어림과 큰 동영상은 원본 길이를 본다")
        #expect(trimmed.editSummary == "길이 0:09")
        #expect(video(nil).badgeText == "0:15")
        #expect(trimmed.drawsEdit == false, "길이만 자르면 썸네일은 원본 그대로다")
        #expect(video(#"{"v":1,"turns":1,"trim":{"start_ms":0,"end_ms":5000}}"#).drawsEdit, "돌리면 썸네일에 기하를 입힌다")
    }

    @Test func serverTrimOutOfRangeIsDecoded() throws {
        let body = Data(#"{"error":"trim_out_of_range","photos":[{"id":"video-1","duration_ms":14990}]}"#.utf8)
        let error = ServerError.decode(status: 409, data: body)
        #expect((error as? PhotoRepositoryError) == .trimOutOfRange("video-1", durationMs: 14_990))
    }
}

// MARK: - 편집 화면의 값

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct VideoEditSessionTests {
    let repository: MockPhotoRepository

    init() throws { repository = MockPhotoRepository(library: try .load()) }

    @Test func startingTrimIsNotAChangeButMovingAHandleIs() async throws {
        let photo = try await repository.photo(id: "photo-27")
        let session = try #require(PhotoEditSession(photo: photo, editor: PhotoEditor(repository: repository)))
        session.startTrim(fileMs: 15_020)
        #expect(!session.hasChanges)
        session.trim?.moveStart(to: 4_000)
        #expect(session.edit.trim == PhotoEdit.Trim(startMs: 4_000, endMs: 15_000))
        #expect(session.hasChanges)
        session.revert()
        #expect(session.edit.trim == nil && session.trim?.isWhole == true)
    }

    /// 끝난 기준: 적용은 edit_json만 바꾼다. 파일보다 조금 긴 서버 길이여도 409 없이 저장된다.
    @Test func applyingSavesOnlyTheEditJson() async throws {
        let before = try await repository.photo(id: "photo-27")
        let session = try #require(PhotoEditSession(photo: before, editor: PhotoEditor(repository: repository)))
        session.startTrim(fileMs: 15_040)
        session.trim?.moveStart(to: 2_000)
        session.trim?.moveEnd(to: 15_040)
        #expect(await session.save())
        let after = try await repository.photo(id: "photo-27")
        #expect(after.editJson == #"{"v":1,"trim":{"start_ms":2000,"end_ms":15000}}"#)
        #expect(after.sha256 == before.sha256 && after.durationMs == before.durationMs && after.bytes == before.bytes)
    }

    @Test func trimLongerThanTheServerIsRefusedLikeTheServer() async throws {
        let edit = #"{"v":1,"trim":{"start_ms":0,"end_ms":15001}}"#
        await #expect(throws: PhotoRepositoryError.trimOutOfRange("photo-27", durationMs: 15_000)) {
            _ = try await repository.saveEdit(edit, of: "photo-27", seen: nil, changeId: PhotoChange.newId())
        }
        #expect(PhotoEditSession.message(for: PhotoRepositoryError.trimOutOfRange("photo-27", durationMs: 15_000)).contains("길게"))
    }

    /// 사진의 "새 사진으로 저장"은 앱을 벗어나도 멈추지 않고 큐에 들어간다(PR 210 그대로).
    @Test func photoCopyKeepsGoingWhenTheAppLeaves() async throws {
        let backend = KeptCopies()
        let copies = EditCopies(repository: repository, backend: backend)
        let session = try #require(PhotoEditSession(photo: try await repository.photo(id: "photo-02"), editor: PhotoEditor(repository: repository)))
        session.turn()
        let saving = Task { await session.saveAsNew(with: copies) }
        while session.state != .saving { await Task.yield() }
        session.cancelCopy(.leftApp)
        #expect(await saving.value)
        #expect(session.state == .editing)
        #expect(await backend.added.map(\.basePhotoId) == ["photo-02"])
    }

    /// 동영상은 앱을 벗어나면 멈추고, 돌아왔을 때 알린다. 큐에는 아무것도 없고 고른 편집은 남는다.
    @Test func videoCopyStopsAndSaysSoWhenTheAppLeaves() async throws {
        let backend = KeptCopies()
        let copies = EditCopies(repository: repository, backend: backend)
        let session = try #require(PhotoEditSession(photo: try await repository.photo(id: "photo-27"), editor: PhotoEditor(repository: repository)))
        session.startTrim(fileMs: 15_000)
        session.trim?.moveStart(to: 2_000)
        let saving = Task { await session.saveAsNew(with: copies) }
        while session.copyProgress == nil { await Task.yield() }
        session.cancelCopy(.leftApp)
        #expect(await saving.value == false)
        #expect(session.state == .failed(PhotoEditSession.stoppedByLeavingApp))
        #expect(session.copyProgress == nil)
        #expect(await backend.added.isEmpty)
        #expect(session.edit.trim == PhotoEdit.Trim(startMs: 2_000, endMs: 15_000), "다시 누를 수 있게 편집은 그대로다")
    }

    /// 사용자가 누른 취소는 알림 없이 편집 화면으로 돌아간다.
    @Test func tappedCancelReturnsQuietly() async throws {
        let backend = KeptCopies()
        let copies = EditCopies(repository: repository, backend: backend)
        let session = try #require(PhotoEditSession(photo: try await repository.photo(id: "photo-27"), editor: PhotoEditor(repository: repository)))
        session.startTrim(fileMs: 15_000)
        session.trim?.moveStart(to: 2_000)
        let saving = Task { await session.saveAsNew(with: copies) }
        while session.copyProgress == nil { await Task.yield() }
        session.cancelCopy()
        #expect(await saving.value == false)
        #expect(session.state == .editing)
        #expect(await backend.added.isEmpty)
    }
}

/// 사본을 받아 두기만 하는 큐.
private actor KeptCopies: EditCopies.Backend {
    private(set) var added: [EditCopy] = []

    func add(_ copy: EditCopy, from folder: URL) throws {
        try? FileManager.default.removeItem(at: folder)
        added.append(copy)
    }

    func copies() -> [EditCopy] { added }
    func retry(_ id: EditCopy.ID) {}
    func remove(_ id: EditCopy.ID) {}
}

// MARK: - 새 동영상 만들기

@Suite(.timeLimit(.minutes(1)))
struct VideoEditCopyTests {
    private let work = URL.temporaryDirectory.appending(path: "video-edit-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func base(_ data: Data, kind: Photo.Kind = .video) -> Photo {
        var photo = Photo.exported(
            "video-1", data: data, fileExtension: "mov", mime: "video/quicktime", kind: kind, folderId: "folder-trip",
            fileName: "IMG_0100.MOV", width: 240, height: 320, durationMs: 4_000
        )
        photo.placeName = "애월"
        return photo
    }

    /// 끝난 기준: 길이만 자르면 다시 압축하지 않는다. 소리, 찍은 날, 위치, 방향, 만든 시각이 그대로다.
    @Test func trimOnlyPassesSamplesThroughWithSoundAndInfo() async throws {
        let data = try await patternMovie()
        var edit = PhotoEdit()
        edit.trim = PhotoEdit.Trim(startMs: 1_000, endMs: 3_000)
        let (folder, copy) = try await VideoEditCopyMaker.make(
            base: base(data), edit: edit, tagIds: ["tag-a"], saveId: "save-1", originals: TestOriginals(data: ["video-1": data]),
            localOriginal: nil, in: work
        )
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appending(path: copy.original)
        let asset = AVURLAsset(url: output)
        #expect(abs(VideoTrim.milliseconds(try await asset.load(.duration)) - 2_000) <= 250)
        #expect(try await !asset.loadTracks(withMediaType: .audio).isEmpty, "소리가 남는다")
        let picture = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let (natural, transform) = try await picture.load(.naturalSize, .preferredTransform)
        #expect(natural == CGSize(width: 320, height: 240) && transform != .identity, "다시 압축하지 않아 방향 값이 그대로다")
        let metadata = try await asset.load(.metadata)
        let texts = try await metadata.asyncValues()
        #expect(texts.contains("2026-10-01T10:00:00+0900"), "찍은 날")
        #expect(texts.contains { $0.hasPrefix("+33.46") }, "위치")
        #expect(movieCreation(try Data(contentsOf: output)) == oldMovieDate, "만든 시각은 원본 값이다")
        #expect(copy.photo.kind == .video && copy.photo.mime == "video/quicktime" && copy.photo.fileName == "IMG_0100.MOV")
        #expect((copy.photo.width, copy.photo.height) == (240, 320))
        #expect(copy.photo.durationMs.map { abs($0 - 2_000) <= 250 } == true, "새 동영상의 길이는 만든 파일의 길이다")
        #expect(copy.photo.editedFromId == "video-1" && copy.photo.editSaveId == "save-1" && copy.photo.placeName == "애월")
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(!left.contains { $0.hasPrefix("base") }, "받은 원본은 다 만든 뒤 지운다")
    }

    /// 끝난 기준: `timeRange`와 자르기. 돌리고 자르면 다시 압축해 화면 크기가 편집한 모양이다.
    @Test func turnAndCropReencodeToTheEditedSize() async throws {
        let data = try await patternMovie()
        var edit = PhotoEdit()
        edit.turns = 1
        edit.crop = PhotoEdit.Crop(x: 0, y: 0, w: 1, h: 0.5)
        edit.trim = PhotoEdit.Trim(startMs: 500, endMs: 2_500)
        let source = work.appending(path: "source.mov")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try data.write(to: source)
        let output = work.appending(path: "out.mov")
        let made = try await VideoEditCopyMaker.export(source, edit: edit, serverMs: 4_000, to: output)
        // 방향 적용 240×320 → 90도 돌려 320×240 → 위쪽 절반 320×120.
        #expect(made.size == CGSize(width: 320, height: 120))
        #expect(abs(made.durationMs - 2_000) <= 250)
        let asset = AVURLAsset(url: output)
        #expect(try await !asset.loadTracks(withMediaType: .audio).isEmpty, "소리는 다시 압축해 남는다")
        let texts = try await asset.load(.metadata).asyncValues()
        #expect(texts.contains("2026-10-01T10:00:00+0900") && texts.contains { $0.hasPrefix("+33.46") }, "찍은 날과 위치")
        #expect(movieCreation(try Data(contentsOf: output)) == oldMovieDate)
    }

    @Test func endPastTheFileStopsAtTheFile() {
        let range = VideoEditCopyMaker.timeRange(of: PhotoEdit.Trim(startMs: 3_500, endMs: 4_100), fileMs: 4_000)
        #expect(VideoTrim.milliseconds(range.start) == 3_000 && VideoTrim.milliseconds(range.end) == 4_000)
        #expect(VideoTrim.milliseconds(VideoEditCopyMaker.timeRange(of: nil, fileMs: 4_000).duration) == 4_000)
    }

    /// 끝난 기준: 남은 공간이 모자라면 받기 전에 알린다. 폴더도 만들지 않는다.
    @Test func notEnoughSpaceStopsBeforeDownloading() async throws {
        let data = try await patternMovie()
        await #expect(throws: VideoEditCopyError.self) {
            try await VideoEditCopyMaker.make(
                base: base(data), edit: PhotoEdit(), tagIds: [], saveId: "save-2", originals: TestOriginals(error: URLError(.badURL)),
                localOriginal: nil, in: work, available: 1_000
            )
        }
        #expect(!FileManager.default.fileExists(atPath: work.appending(path: "save-2").path))
        let needed = VideoEditCopyMaker.neededBytes(base: base(data), edit: PhotoEdit(), downloads: true)
        #expect(needed == data.count * 2 + VideoEditCopyMaker.spaceMargin)
        var trimmed = PhotoEdit()
        trimmed.trim = PhotoEdit.Trim(startMs: 0, endMs: 2_000)
        #expect(VideoEditCopyMaker.neededBytes(base: base(data), edit: trimmed, downloads: false) < needed / 2 + VideoEditCopyMaker.spaceMargin)
    }

    /// 끝난 기준: 취소하면 반쪽 파일을 남기지 않는다.
    @Test func cancellingLeavesNoFolder() async throws {
        let data = try await patternMovie()
        var edit = PhotoEdit()
        edit.turns = 1
        let saveBase = base(data)
        let work = work
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await VideoEditCopyMaker.make(
                base: saveBase, edit: edit, tagIds: [], saveId: "save-3", originals: TestOriginals(data: ["video-1": data]),
                localOriginal: nil, in: work
            )
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: work.appending(path: "save-3").path))
    }

    /// 4초짜리 무늬 영상. 10fps로 1초마다 색이 바뀌고, 세로로 든 폰처럼 돌려 둔다(방향 적용 240×320).
    /// 소리(무음이 아닌 톤), 찍은 날, 위치, 기종을 적고 만든 시각은 2014년이다.
    private func patternMovie(seconds: Int = 4) async throws -> Data {
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            return item
        }
        writer.metadata = [
            item(.quickTimeMetadataCreationDate, "2026-10-01T10:00:00+0900"),
            item(.quickTimeMetadataLocationISO6709, "+33.4600+126.3100/"),
            item(.quickTimeMetadataMake, "Test"),
        ]
        let picture = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240,
        ])
        picture.transform = CGAffineTransform(rotationAngle: .pi / 2)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: picture, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240,
        ])
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
        ])
        writer.add(picture)
        writer.add(sound)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        // 화면 한 장(0.1초)마다 같은 길이의 소리를 넣는다. 한쪽만 먼저 많이 쓰면 쓰는 쪽이 다른 쪽을 기다리며 멈춘다.
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44_100, channels: 1, interleaved: true)!
        let chunk = 4_410
        for frame in 0..<(seconds * 10) {
            let samples = (0..<chunk).map { Int16(sin(Double(frame * chunk + $0) * 2 * .pi * 440 / 44_100) * 8_000) }
            let bytes = samples.withUnsafeBytes { Data($0) }
            let block = try CMBlockBuffer(length: bytes.count)
            try bytes.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
            let audio = try CMSampleBuffer(
                dataBuffer: block, formatDescription: format.formatDescription, numSamples: chunk,
                sampleTimings: [CMSampleTimingInfo(
                    duration: CMTime(value: 1, timescale: 44_100), presentationTimeStamp: CMTime(value: CMTimeValue(frame * chunk), timescale: 44_100),
                    decodeTimeStamp: .invalid
                )],
                sampleSizes: [2]
            )
            while !sound.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            sound.append(audio)
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            fill(buffer!, shade: UInt8(40 + 50 * (frame / 10 % 4)))
            while !picture.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        picture.markAsFinished()
        sound.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(seconds), timescale: 1))
        await writer.finishWriting()
        #expect(writer.status == .completed)
        try MovieFile(url).setCreationTime(MovieFile.movieTime(of: oldMovieDate))
        return try Data(contentsOf: url)
    }

    private func fill(_ buffer: CVPixelBuffer, shade: UInt8) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        memset(CVPixelBufferGetBaseAddress(buffer), Int32(shade), CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer))
    }
}

private extension [AVMetadataItem] {
    func asyncValues() async throws -> [String] {
        var values: [String] = []
        for item in self { if let text = try await item.load(.stringValue) { values.append(text) } }
        return values
    }
}

import AVFoundation
import Foundation
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Chaenpics

/// 사진 편집 조각 2b(docs/PHOTO_EDIT.md 7절): 확대한 원본, 위젯, 라이브 포토 영상에 편집을 입힌다.
/// 그림은 모두 한 색 바탕에 왼쪽 위 4분의 1만 어둡다. 90도 돌리면 어두운 곳이 오른쪽 위로 가서, 부호가 틀리면 걸린다.

private let turned = #"{"v":1,"turns":1}"#
private let turnedAndCropped = #"{"v":1,"turns":1,"crop":{"x":0.25,"y":0,"w":0.75,"h":0.75}}"#

private func photo(_ id: Photo.ID = "photo", width: Int = 4000, height: Int = 3000, editJson: String?) -> Photo {
    var photo = Photo.exported(id, width: width, height: height)
    photo.editJson = editJson
    return photo
}

/// 화면 좌표(왼쪽 위 원점)의 비율 자리의 밝기. 0이 검정, 1이 흰색.
private func brightness(of image: CGImage, at point: CGPoint) throws -> CGFloat {
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = try #require(CGContext(
        data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let x = (point.x * CGFloat(image.width)).rounded(.down)
    let y = (point.y * CGFloat(image.height)).rounded(.down)
    context.draw(image, in: CGRect(x: -x, y: y - CGFloat(image.height) + 1, width: CGFloat(image.width), height: CGFloat(image.height)))
    return CGFloat(Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])) / (3 * 255)
}

/// 어두운 곳이 오른쪽 위 하나인지. 왼쪽 위와 오른쪽 아래는 밝다.
private func darkOnlyTopRight(_ image: CGImage, file: String = #fileID, line: Int = #line) throws {
    let dark = try brightness(of: image, at: CGPoint(x: 0.85, y: 0.15))
    let left = try brightness(of: image, at: CGPoint(x: 0.1, y: 0.15))
    let below = try brightness(of: image, at: CGPoint(x: 0.85, y: 0.9))
    #expect(dark < left - 0.1 && dark < below - 0.1, "어두운 곳이 오른쪽 위가 아니다: \(dark), \(left), \(below)")
}

/// 바탕은 밝은 회색이고 그림의 왼쪽 위 4분의 1이 어둡다. `orientation`이 6이면 픽셀은 가로로 누워 있고 화면에는 세워 보인다.
private func writeMarkedImage(width: Int, height: Int, orientation: Int = 1) throws -> URL {
    let rotated = orientation >= 5
    let (pixelWidth, pixelHeight) = rotated ? (height, width) : (width, height)
    let context = try #require(CGContext(
        data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ))
    context.setFillColor(UIColor(white: 0.8, alpha: 1).cgColor)
    context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
    context.setFillColor(UIColor(white: 0.1, alpha: 1).cgColor)
    // 방향 6은 픽셀을 화면 시계 방향으로 90도 돌려 보인다. 보이는 왼쪽 위는 픽셀의 왼쪽 아래다(CGContext는 y가 위라 y 0부터).
    let rect = rotated
        ? CGRect(x: 0, y: 0, width: CGFloat(pixelWidth) / 2, height: CGFloat(pixelHeight) / 2)
        : CGRect(x: 0, y: CGFloat(pixelHeight) / 2, width: CGFloat(pixelWidth) / 2, height: CGFloat(pixelHeight) / 2)
    context.fill(rect)
    let url = URL.temporaryDirectory.appending(path: "edit-zoom-\(UUID().uuidString).jpg")
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), [kCGImagePropertyOrientation: orientation] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return url
}

@Suite(.timeLimit(.minutes(1)))
struct ZoomedEditTests {
    /// 끝난 기준: 확대 기준이 편집 뒤 크기다. 썸네일로 흐린지 견주는 원본의 긴 변이 자른 뒤의 긴 변이다.
    @Test func shownEdgeIsEditedSize() {
        #expect(ZoomedOriginal.shownEdge(of: photo(width: 4032, height: 3024, editJson: nil)) == 4032)
        #expect(ZoomedOriginal.shownEdge(of: photo(width: 4032, height: 3024, editJson: turnedAndCropped)) == 3024)
        #expect(ZoomedOriginal.shownEdge(of: photo(width: 4032, height: 3024, editJson: #"{"v":1,"crop":{"x":0,"y":0,"w":0.25,"h":0.5}}"#)) == 1512)
        // 4,800만 화소 원본을 돌리기만 하면 지금처럼 4096에서 멈춘다.
        #expect(ZoomedOriginal.shownEdge(of: photo(width: 8064, height: 6048, editJson: turned)) == ZoomedOriginal.maxEdge)
        // 모르는 편집은 원본 그대로 보인다.
        #expect(ZoomedOriginal.shownEdge(of: photo(width: 4032, height: 3024, editJson: #"{"v":2}"#)) == 4032)
    }

    /// 큰 원본을 통째로 풀지 않는다. 편집한 그림에 필요한 만큼만 풀고, 많이 잘라도 `maxDecodedPixels`를 넘지 않는다.
    @Test func decodesOnlyWhatTheEditNeeds() throws {
        let large = CGSize(width: 8064, height: 6048)
        let budget = Double(ZoomedOriginal.maxDecodedPixels)
        func decodedPixels(_ json: String) throws -> Double {
            guard case .edited(let edit) = PhotoEdit.read(json) else { throw CancellationError() }
            let edge = Double(ZoomedOriginal.decodedEdge(of: large, edit: edit))
            return edge * edge * 6048 / 8064
        }
        // 자르지 않고 돌리기만 하면 편집 전과 같은 4096으로 푼다.
        guard case .edited(let turn) = PhotoEdit.read(turned) else { throw CancellationError() }
        #expect(ZoomedOriginal.decodedEdge(of: large, edit: turn) == ZoomedOriginal.maxEdge)
        // 4분의 1만 남기면 원본 크기가 필요하지만 상한에서 멈춘다(긴 변 4730).
        let quarter = #"{"v":1,"crop":{"x":0.25,"y":0.25,"w":0.5,"h":0.5}}"#
        #expect(try decodedPixels(quarter) <= budget)
        #expect(try decodedPixels(quarter) > budget * 0.99)
        // 1200만 화소 원본을 반만 남기면 원본 크기 그대로 풀어 또렷하다.
        guard case .edited(let half) = PhotoEdit.read(quarter) else { throw CancellationError() }
        #expect(ZoomedOriginal.decodedEdge(of: CGSize(width: 4032, height: 3024), edit: half) == 4032)
        // 각도를 주면 그림을 s배 키워 보이는 원본이 1/s로 줄어, 같은 출력에 s배 더 풀되 상한 안이다.
        // 10도, 4:3이면 s = cos 10° + sin 10° × 4/3 = 1.21634.
        guard case .edited(let tilted) = PhotoEdit.read(#"{"v":1,"angle":10}"#) else { throw CancellationError() }
        // 1200만 화소: 4032 × 1.21634 = 4905이 필요하지만 원본보다 크게 풀지 않아 4032.
        #expect(ZoomedOriginal.decodedEdge(of: CGSize(width: 4032, height: 3024), edit: tilted) == 4032)
        // 4,800만 화소: 4096 × 1.21634 = 4983이 필요하지만 넓이 상한(8064 × √(4096² / (8064 × 6048)) = 4729)에서 멈춘다.
        #expect(ZoomedOriginal.decodedEdge(of: large, edit: tilted) == 4729)
    }

    /// 원본에 편집을 입혀 읽는다. 크기는 편집 뒤 크기, 어두운 곳은 돌린 자리다. EXIF 방향이 있는 원본도 같다.
    @Test(arguments: [1, 6])
    func decodesWithEdit(orientation: Int) throws {
        let url = try writeMarkedImage(width: 400, height: 300, orientation: orientation)
        defer { try? FileManager.default.removeItem(at: url) }

        let image = try #require(ZoomedOriginal.decode(url, photo: photo(editJson: turnedAndCropped))?.cgImage)
        // 400×300 → 돌려 300×400 → 가로 0.75, 세로 0.75.
        #expect((image.width, image.height) == (225, 300))
        try darkOnlyTopRight(image)

        // 편집이 없으면 지금처럼 원본 그대로다.
        let original = try #require(ZoomedOriginal.decode(url, photo: photo(editJson: nil))?.cgImage)
        #expect((original.width, original.height) == (400, 300))
        #expect(try brightness(of: original, at: CGPoint(x: 0.1, y: 0.1)) < brightness(of: original, at: CGPoint(x: 0.9, y: 0.1)) - 0.1)
    }

    /// 편집이 바뀐 직후 옛 편집으로 그린 원본을 보이지 않고, 다시 키우면 새 편집으로 받는다. 늦게 끝난 옛 받기는 버린다.
    @MainActor @Test func editChangeHidesOldOriginal() async throws {
        let gate = Gate()
        let original = ZoomedOriginal { photo in
            _ = await gate.enter()
            return UIGraphicsImageRenderer(size: CGSize(width: photo.editJson == nil ? 4 : 3, height: 3)).image { _ in }
        }
        let before = photo(editJson: turned)
        original.load(before)
        await gate.waitForCalls(1)
        let after = photo(editJson: turnedAndCropped)
        // 받는 중에 편집이 바뀌었다.
        original.load(after)
        await gate.waitForCalls(2)
        await gate.open(1)
        try await Task.sleep(for: .milliseconds(20))
        #expect(original.image(of: before.id, editJson: turned) == nil)
        #expect(original.image(of: after.id, editJson: turnedAndCropped) == nil)

        await gate.open(2)
        try await waitUntil { original.image(of: after.id, editJson: turnedAndCropped) != nil }
        #expect(original.image(of: after.id, editJson: turned) == nil)
        #expect(original.image(of: after.id, editJson: nil) == nil)

        // 원래대로 한 사진은 다시 받는다.
        original.load(photo(editJson: nil))
        await gate.waitForCalls(3)
        await gate.open(3)
        try await waitUntil { original.image(of: after.id, editJson: nil)?.size.width == 4 }
    }
}

/// 끝난 기준: 위젯 파일 이름에 해시, 원래대로 하면 다시 그림.
struct WidgetEditTests {
    private let root = URL.temporaryDirectory.appending(path: "widget-edit-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let now = try! Date("2026-12-22T03:00:00Z", strategy: .iso8601)
    private let seoul = TimeZone(identifier: "Asia/Seoul")!

    /// 받은 편지함의 photo-07을 `editJson`으로 바꿔 위젯 목록을 쓰고, 그 사진의 위젯 썸네일을 돌려준다.
    private func refresh(editJson: String?) async throws -> (name: String, image: CGImage) {
        var library = try MockLibrary.load()
        let index = try #require(library.photos.firstIndex { $0.id == "photo-07" })
        library.photos[index].editJson = editJson
        let store = WidgetStore(root: root)
        let feeds = try await WidgetSupplier(repository: MockPhotoRepository(library: library), store: store).refresh(now: now, timeZone: seoul)
        let shown = try #require(feeds.feed(for: .folder(id: "folder-inbox"))?.picks.first { $0.photoId == "photo-07" })
        let image = try #require(UIImage(contentsOfFile: store.thumbnailURL(shown.thumbnail).path(percentEncoded: false))?.cgImage)
        #expect((image.width, image.height) == (WidgetSupplier.thumbnailSide, WidgetSupplier.thumbnailSide))
        // 중간 위젯의 가로 썸네일도 같은 편집을 입혀 이름이 편집을 따른다.
        let wide = try #require(UIImage(contentsOfFile: store.thumbnailURL(WidgetStore.wideName(of: shown.thumbnail)).path(percentEncoded: false)))
        #expect(wide.size == WidgetSupplier.wideSize)
        return (shown.thumbnail, image)
    }

    @Test func nameFollowsEditAndRevertRedraws() async throws {
        let edited = try await refresh(editJson: turnedAndCropped)
        #expect(edited.name == PhotoFileCache.editedFileName(of: "photo-07", editJson: turnedAndCropped))
        #expect(edited.name != WidgetSupplier.thumbnailName(of: "photo-07"))
        // 편집을 입힌 뒤 가운데를 잘라, 어두운 곳이 오른쪽 위다.
        try darkOnlyTopRight(edited.image)

        // 다른 편집이면 다른 이름으로 새로 그린다.
        let other = try await refresh(editJson: turned)
        #expect(other.name == PhotoFileCache.editedFileName(of: "photo-07", editJson: turned))
        #expect(other.name != edited.name)

        // 원래대로 하면 편집 전 이름과 그림으로 돌아간다. 목데이터는 편집 없는 사진을 한 색으로 그려 어두운 곳이 없다.
        let reverted = try await refresh(editJson: nil)
        #expect(reverted.name == WidgetSupplier.thumbnailName(of: "photo-07"))
        let corners = try [CGPoint(x: 0.1, y: 0.15), CGPoint(x: 0.85, y: 0.15)].map { try brightness(of: reverted.image, at: $0) }
        #expect(abs(corners[0] - corners[1]) < 0.05)
    }

    /// 편집이 없거나 앱이 모르는 편집인 사진은 지금처럼 사진 id만으로 이름을 짓는다.
    @Test func uneditedNameUnchanged() {
        #expect(WidgetSupplier.thumbnailName(of: photo("p", editJson: nil)) == WidgetSupplier.thumbnailName(of: "p"))
        #expect(WidgetSupplier.thumbnailName(of: photo("p", editJson: #"{"v":2}"#)) == WidgetSupplier.thumbnailName(of: "p"))
        #expect(WidgetSupplier.thumbnailName(of: photo("p", editJson: turned)) != WidgetSupplier.thumbnailName(of: "p"))
    }
}

/// 끝난 기준: 편집한 라이브 포토가 편집 전 영상을 재생하지 않는다.
@Suite(.timeLimit(.minutes(1)))
struct LiveVideoEditTests {
    /// 세로로 찍은 영상처럼 픽셀은 가로(160×120)로 두고 `preferredTransform`으로 90도 돌려 세운다(보이는 크기 120×160).
    /// 보이는 그림의 왼쪽 위 4분의 1이 어둡다.
    private func writeVideo(rotated: Bool) async throws -> URL {
        let url = URL.temporaryDirectory.appending(path: "edit-live-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let (width, height) = (160, 120)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        // 픽셀을 화면 시계 방향으로 90도 돌려 보인다.
        if rotated { input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0) }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for second in 0..<2 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            let pool = try #require(adaptor.pixelBufferPool)
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            let frame = try #require(buffer)
            CVPixelBufferLockBaseAddress(frame, [])
            let context = try #require(CGContext(
                data: CVPixelBufferGetBaseAddress(frame), width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(frame), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ))
            context.setFillColor(UIColor(white: 0.8, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(UIColor(white: 0.1, alpha: 1).cgColor)
            // 돌려 세우면 보이는 왼쪽 위는 픽셀의 왼쪽 아래다(CGContext는 y가 위라 y 0부터).
            context.fill(rotated
                ? CGRect(x: 0, y: 0, width: width / 2, height: height / 2)
                : CGRect(x: 0, y: height / 2, width: width / 2, height: height / 2))
            CVPixelBufferUnlockBaseAddress(frame, [])
            #expect(adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(second), timescale: 1)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return url
    }

    /// `videoComposition`을 입혀 보이는 첫 프레임.
    private func firstFrame(of asset: AVAsset, _ composition: AVVideoComposition) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = composition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .positiveInfinity
        return try await generator.image(at: .zero).image
    }

    @Test(arguments: [false, true])
    func videoGetsSameGeometry(rotated: Bool) async throws {
        let url = try await writeVideo(rotated: rotated)
        defer { try? FileManager.default.removeItem(at: url) }
        guard case .edited(let edit) = PhotoEdit.read(turnedAndCropped) else { throw CancellationError() }

        let asset = AVURLAsset(url: url)
        let composition = try await edit.videoComposition(for: asset)
        // 보이는 영상 W×H → 돌려 H×W → 가로 0.75, 세로 0.75.
        let shown = rotated ? CGSize(width: 120, height: 160) : CGSize(width: 160, height: 120)
        #expect(composition.renderSize == edit.outputPixels(of: shown))
        let frame = try await firstFrame(of: asset, composition)
        #expect(CGSize(width: frame.width, height: frame.height) == composition.renderSize)
        try darkOnlyTopRight(frame)
    }

    /// 편집한 사진은 `videoComposition`을 만들기 전에도, 만들지 못해도 편집 전 영상을 틀지 않고 사진으로 돌아간다.
    @MainActor @Test func editedPhotoNeverPlaysOriginalVideo() async throws {
        var ended = 0
        let coordinator = LiveVideoPlayer.Coordinator { ended += 1 }
        let player = AVPlayer()
        let missing = URL.temporaryDirectory.appending(path: "missing-\(UUID().uuidString).mov")
        coordinator.start(player, url: missing, editJson: turned)
        #expect(player.currentItem == nil)
        try await waitUntil { ended == 1 }
        #expect(player.currentItem == nil)
        coordinator.stop()
    }

    /// 편집한 사진은 `videoComposition`을 붙여 틀고, 편집이 없는 사진은 지금처럼 영상을 그대로 바로 튼다.
    @MainActor @Test func playsEditedItemOnlyForEditedPhoto() async throws {
        let url = try await writeVideo(rotated: false)
        defer { try? FileManager.default.removeItem(at: url) }

        let edited = AVPlayer()
        let editedCoordinator = LiveVideoPlayer.Coordinator {}
        editedCoordinator.start(edited, url: url, editJson: turnedAndCropped)
        try await waitUntil { edited.currentItem != nil }
        #expect(edited.currentItem?.videoComposition?.renderSize == CGSize(width: 90, height: 120))
        editedCoordinator.stop()

        for editJson in [nil, #"{"v":2,"turns":1}"#] {
            let plain = AVPlayer()
            let coordinator = LiveVideoPlayer.Coordinator {}
            coordinator.start(plain, url: url, editJson: editJson)
            #expect(plain.currentItem != nil)
            #expect(plain.currentItem?.videoComposition == nil)
            coordinator.stop()
            plain.pause()
        }
        edited.pause()
    }
}

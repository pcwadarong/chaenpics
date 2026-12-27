import Testing
import UIKit
import VisionKit
@testable import Chaenpics

/// 사진 화면의 글자 고르기. 보고 있는 한 장만, 장이 멈춘 뒤에 읽고, 넘기면 앞 장의 읽기는 버린다.
@MainActor
struct LiveTextTests {
    /// 읽은 그림을 들고 있는 가짜 결과.
    final class FakeAnalysis {
        let image: UIImage
        init(image: UIImage) { self.image = image }
    }

    private typealias Reader = LiveTextReader<FakeAnalysis>

    private let first = UIImage()
    private let second = UIImage()

    /// 읽기를 `gate`에서 멈춰 둔다.
    private func reader(gate: Gate? = nil, settleDelay: Duration = .zero) -> Reader {
        Reader(settleDelay: settleDelay) { image in
            if let gate { _ = await gate.enter() }
            return FakeAnalysis(image: image)
        }
    }

    private func key(_ photo: Photo, _ image: UIImage) -> Reader.Key? {
        Reader.key(photo: photo, image: image, isTurning: false, isSupported: true)
    }

    @Test("멈춘 사진만 읽고, 넘기는 중이거나 그림이 없거나 동영상이거나 지원하지 않는 기기면 읽지 않아야 한다")
    func whatToRead() {
        let photo = Photo.exported("a")
        #expect(Reader.key(photo: photo, image: first, isTurning: false, isSupported: true) != nil)
        #expect(Reader.key(photo: photo, image: first, isTurning: true, isSupported: true) == nil)
        #expect(Reader.key(photo: photo, image: nil, isTurning: false, isSupported: true) == nil)
        #expect(Reader.key(photo: nil, image: first, isTurning: false, isSupported: true) == nil)
        #expect(Reader.key(photo: photo, image: first, isTurning: false, isSupported: false) == nil)
        #expect(key(Photo.exported("v", kind: .video, durationMs: 1000), first) == nil)
        #expect(key(Photo.exported("r", kind: .screenRecording, durationMs: 1000), first) == nil)
        // 라이브 포토와 스크린샷은 사진이라 읽는다.
        #expect(key(Photo.exported("l", liveVideo: Data("영상".utf8)), first) != nil)
        #expect(key(Photo.exported("s", kind: .screenshot), first) != nil)
        // 편집을 바꾸거나 원본으로 바꿔 그리면 다른 그림이라 다시 읽는다.
        #expect(key(photo, first) != key(photo, second))
    }

    @Test("넘기면 앞 사진의 읽기 결과를 버리고 지금 사진의 결과만 보여야 한다")
    func turningCancelsEarlierRead() async throws {
        let gate = Gate()
        let reader = reader(gate: gate)
        let a = try #require(key(Photo.exported("a"), first))
        let b = try #require(key(Photo.exported("b"), second))

        // `task(id:)`처럼 키가 바뀌면 앞의 일을 취소하고 새로 시작한다.
        let readA = Task { await reader.read(a, image: first) }
        await gate.waitForCalls(1)
        readA.cancel()
        let readB = Task { await reader.read(b, image: second) }
        await gate.waitForCalls(2)
        // 앞의 읽기가 늦게 끝나도 결과를 넣지 않는다.
        await gate.open(1)
        await readA.value
        #expect(reader.analysis(for: a) == nil)
        #expect(reader.analysis(for: b) == nil)

        await gate.open(2)
        await readB.value
        #expect(reader.analysis(for: b)?.image === second)
        #expect(reader.analysis(for: a) == nil)
    }

    @Test("장이 멈춘 뒤 잠시 기다리는 동안 넘기면 그 장은 읽지 않아야 한다")
    func passingPhotoIsNotRead() async throws {
        let gate = Gate()
        let reader = reader(gate: gate, settleDelay: .seconds(10))
        let a = try #require(key(Photo.exported("a"), first))
        let read = Task { await reader.read(a, image: first) }
        try await Task.sleep(for: .milliseconds(20))
        read.cancel()
        await read.value
        #expect(await gate.calls == 0)
        #expect(reader.analysis(for: a) == nil)
    }

    @Test("넘기다 말고 돌아오거나 같은 그림이면 다시 읽지 않아야 한다")
    func sameImageIsReadOnce() async throws {
        let gate = Gate()
        let reader = reader(gate: gate)
        let a = try #require(key(Photo.exported("a"), first))
        let read = Task { await reader.read(a, image: first) }
        await gate.waitForCalls(1)
        await gate.open(1)
        await read.value

        // 넘기는 동안(키가 nil)도 결과를 두고, 같은 키로 돌아오면 읽지 않는다.
        await reader.read(nil, image: nil)
        #expect(reader.analysis(for: a) != nil)
        await reader.read(a, image: first)
        #expect(await gate.calls == 1)
        #expect(reader.analysis(for: a)?.image === first)
    }

    @Test("글자 판의 그림 자리는 맞춘 크기, 정보를 올린 정도, 확대를 따라야 한다")
    func contentsRect() {
        let bounds = CGSize(width: 400, height: 800)
        // 가로 사진은 폭에 맞고 위아래 가운데에 놓인다.
        let fitted = LiveTextLayout.contentsRect(image: CGSize(width: 4000, height: 2000), bounds: bounds, fill: 0, zoom: PhotoZoom())
        #expect(fitted == CGRect(x: 0, y: 0.375, width: 1, height: 0.25))
        // 정보를 다 올리면 자리를 채운다(높이에 맞춰 폭이 넘친다).
        let filled = LiveTextLayout.contentsRect(image: CGSize(width: 4000, height: 2000), bounds: bounds, fill: 1, zoom: PhotoZoom())
        #expect(filled == CGRect(x: -1.5, y: 0, width: 4, height: 1))
        // 두 배로 키워 오른쪽으로 100pt 옮겼다.
        let zoomed = LiveTextLayout.contentsRect(
            image: CGSize(width: 4000, height: 2000), bounds: bounds, fill: 0,
            zoom: PhotoZoom(scale: 2, offset: CGSize(width: 100, height: 0))
        )
        #expect(zoomed == CGRect(x: -0.25, y: 0.25, width: 2, height: 0.5))
    }

    @Test("기기의 글자 읽기가 한국어와 영어를 읽어야 한다", .enabled(if: ImageAnalyzer.isSupported))
    func readsKoreanAndEnglish() async throws {
        let languages = ImageAnalyzer.supportedTextRecognitionLanguages
        #expect(languages.contains { $0.hasPrefix("ko") })
        #expect(languages.contains { $0.hasPrefix("en") })
        let size = CGSize(width: 1600, height: 1200)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            MockText.draw(on: "photo-09", in: size)
        }
        let reader = LiveTextReader<ImageAnalysis>.device()
        let key = try #require(LiveTextReader<ImageAnalysis>.key(
            photo: Photo.exported("photo-09"), image: image, isTurning: false, isSupported: true
        ))
        await reader.read(key, image: image)
        let analysis = try #require(reader.analysis(for: key))
        #expect(analysis.hasResults(for: .text))
        let text = analysis.transcript
        #expect(text.contains("영업시간"))
        #expect(text.contains("Open daily"))
        #expect(text.contains("02-123-4567"))
    }
}

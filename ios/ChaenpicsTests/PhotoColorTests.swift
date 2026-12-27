import AVFoundation
import CoreImage
import Foundation
import Testing
import UIKit
@testable import Chaenpics

/// 고정값 파일(docs/fixtures/photo-edit-v1.json)의 색 묶음. 값은 앱 코드가 아니라 `make_color_fixtures.py`가 문서의 식으로 따로 계산했다.
private struct ColorFixtures: Decodable {
    struct Formula: Decodable {
        let name: String
        let rgb: [Double]
        let color: [String: Int]
        let output: [Double]
    }

    struct Table: Decodable {
        struct Cell: Decodable {
            let cell: [Int]
            let offset: Int
            let rgba: [Double]
        }

        let name: String
        let color: [String: Int]
        let cells: [Cell]
    }

    struct Applied: Decodable {
        let name: String
        let color: [String: Int]
        let size: [Int]
        let pixels: [[UInt8]]
        let output: [[UInt8]]
    }

    struct P3: Decodable {
        struct Block: Decodable {
            let at: [Int]
            let p3: [UInt8]
            let srgb: [UInt8]
            let edited: [UInt8]
        }

        let size: [Int]
        let jpeg_base64: String
        let color: [String: Int]
        let blocks: [Block]
    }

    let color: [Formula]
    let lut: [Table]
    let applied: [Applied]
    let p3: P3

    static func load() throws -> ColorFixtures {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "photo-edit-v1", withExtension: "json"))
        return try JSONDecoder().decode(ColorFixtures.self, from: Data(contentsOf: url))
    }
}

private final class BundleToken {}

private func colorEdit(_ color: [String: Int]) -> PhotoEdit {
    var edit = PhotoEdit()
    edit.color = color
    return edit
}

/// sRGB 8비트 RGBA 그림.
private func srgbImage(width: Int, height: Int, pixels: [[UInt8]]) throws -> UIImage {
    let bytes = Data(pixels.flatMap { $0 + [255] })
    let provider = try #require(CGDataProvider(data: bytes as CFData))
    let image = try #require(CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: PhotoColor.sRGB,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent
    ))
    return UIImage(cgImage: image, scale: 1, orientation: .up)
}

/// 그림을 sRGB 8비트로 읽는다. 왼쪽 위부터 한 줄씩이다. 그리지 못하면 빈 배열이다.
private func srgbPixels(of cgImage: CGImage) -> [[UInt8]] {
    let width = cgImage.width, height = cgImage.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    // 그리는 동안 버퍼가 살아 있게 한 블록 안에서 만들고 그린다.
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
        guard let context = CGContext(
            data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: PhotoColor.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    return drawn ? (0..<width * height).map { Array(bytes[$0 * 4..<$0 * 4 + 3]) } : []
}

private func within(_ a: [UInt8], _ b: [UInt8], _ tolerance: Int) -> Bool {
    zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= tolerance }
}

/// 끝난 기준(docs/PHOTO_EDIT.md 7절 조각 4): 4-3 표의 iOS 줄 모두 허용 오차 안, 색 값이 모두 0이면 표를 입히지 않음.
@Suite(.timeLimit(.minutes(1)))
struct PhotoColorTests {
    fileprivate let fixtures: ColorFixtures

    init() throws { fixtures = try .load() }

    @Test func formulaMatchesFixtures() {
        for fixture in fixtures.color {
            let output = PhotoColor.apply(fixture.color, to: SIMD3(fixture.rgb[0], fixture.rgb[1], fixture.rgb[2]))
            let difference = [output.x - fixture.output[0], output.y - fixture.output[1], output.z - fixture.output[2]].map(abs).max() ?? 0
            #expect(difference <= 0.0005, "\(fixture.name): \(output)")
        }
    }

    /// 칸의 자리(r이 가장 빨리 바뀜)와 값. 자리를 거꾸로 적으면 (8, 20, 30)과 (31, 2, 17) 칸이 틀린다.
    @Test func tableMatchesFixtures() throws {
        for fixture in fixtures.lut {
            let data = PhotoColor.cube(fixture.color)
            let floats = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            #expect(floats.count == 33 * 33 * 33 * 4)
            for cell in fixture.cells {
                let (i, j, k) = (cell.cell[0], cell.cell[1], cell.cell[2])
                #expect(cell.offset == ((k * 33 + j) * 33 + i) * 4)
                let value = floats[cell.offset..<cell.offset + 4].map(Double.init)
                let close = zip(value, cell.rgba).allSatisfy { abs($0 - $1) <= 0.001 }
                #expect(close, "\(fixture.name) \(cell.cell): \(value)")
            }
        }
    }

    /// `CIColorCubeWithColorSpace`가 칸 사이를 삼선형으로 읽는지. 고정값은 삼선형 보간으로 계산했다.
    @Test func appliedImageMatchesFixtures() throws {
        for fixture in fixtures.applied {
            let image = try srgbImage(width: fixture.size[0], height: fixture.size[1], pixels: fixture.pixels)
            let drawn = try #require(colorEdit(fixture.color).rendered(image)?.cgImage)
            let pixels = srgbPixels(of: drawn)
            for (index, expected) in fixture.output.enumerated() {
                #expect(within(pixels[index], expected, 2), "\(fixture.name) \(fixture.pixels[index]): \(pixels[index]) ≠ \(expected)")
            }
        }
    }

    /// Display P3 ICC가 붙은 JPEG를 sRGB로 바꾼 값, 그 위에 표를 입힌 값. sRGB 밖의 색은 채널마다 잘린다.
    @Test func displayP3ImageMatchesFixtures() throws {
        let fixture = fixtures.p3
        let data = try #require(Data(base64Encoded: fixture.jpeg_base64))
        let image = try #require(UIImage(data: data))
        #expect(image.cgImage?.colorSpace?.name == CGColorSpace.displayP3)

        let source = try #require(PhotoEdit.upright(image))
        let converted = try #require(PhotoEdit.render(source, colorSpace: PhotoColor.sRGB))
        let edited = try #require(colorEdit(fixture.color).rendered(image)?.cgImage)
        #expect(edited.width == fixture.size[0] && edited.height == fixture.size[1])
        let convertedPixels = srgbPixels(of: converted), editedPixels = srgbPixels(of: edited)
        for block in fixture.blocks {
            let index = block.at[1] * fixture.size[0] + block.at[0]
            #expect(within(convertedPixels[index], block.srgb, 2), "P3 \(block.p3) → sRGB \(convertedPixels[index]) ≠ \(block.srgb)")
            #expect(within(editedPixels[index], block.edited, 2), "P3 \(block.p3) 편집 \(editedPixels[index]) ≠ \(block.edited)")
        }
    }

    /// 편집 화면 미리보기는 Display P3로 그린다. 색 값이 0이면 P3 사진의 sRGB 밖 색(P3 빨강)이 그대로 남고,
    /// 색을 주면 저장한 그림(sRGB)을 P3로 옮긴 값과 8비트 2 안에서 같다.
    @Test func previewKeepsDisplayP3AndMatchesSaved() throws {
        // 화면(P3)이 읽는 값으로 견주려고 상수와 따로 둔다.
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        #expect(ColorPhotoView.colorSpace.name == CGColorSpace.displayP3)
        // P3 빨강(sRGB 밖)과 두 색 공간에서 값이 다른 P3 주황. sRGB로 그리면 주황의 바이트가 달라진다.
        let bytes = Data([255, 0, 0, 255, 200, 100, 50, 255])
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let cgImage = try #require(CGImage(
            width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8, space: p3,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent
        ))
        let image = UIImage(cgImage: cgImage, scale: 1, orientation: .up)
        let source = try #require(PhotoEdit.upright(image))
        let context = CIContext(options: [.cacheIntermediates: false])

        func p3Pixels(_ draw: (CIRenderDestination) throws -> Void) rethrows -> [[UInt8]] {
            var out = [UInt8](repeating: 0, count: 8)
            try out.withUnsafeMutableBytes { buffer in
                let destination = CIRenderDestination(
                    bitmapData: buffer.baseAddress!, width: 2, height: 1, bytesPerRow: 8, format: .RGBA8
                )
                destination.colorSpace = p3
                try draw(destination)
            }
            return [Array(out[0..<3]), Array(out[4..<7])]
        }
        func preview(_ color: [String: Int]) throws -> [[UInt8]] {
            try p3Pixels { destination in
                let task = try #require(ColorPhotoView.draw(source, color: color, to: destination, context: context))
                _ = try task.waitUntilCompleted()
            }
        }

        let plain = try preview([:])
        #expect(plain == [[255, 0, 0], [200, 100, 50]], "색 0 미리보기 \(plain)")

        let color = ["warmth": 40, "contrast": 25]
        let saved = try #require(colorEdit(color).rendered(image)?.cgImage)
        #expect(saved.colorSpace?.name == CGColorSpace.sRGB)
        let savedInP3 = try p3Pixels { destination in
            destination.isFlipped = true
            _ = try context.startTask(toRender: CIImage(cgImage: saved), to: destination).waitUntilCompleted()
        }
        let edited = try preview(color)
        for index in 0..<2 {
            #expect(within(edited[index], savedInP3[index], 2), "미리보기 \(edited[index]) ≠ 저장본 \(savedInP3[index])")
        }
    }

    /// 값이 모두 0이면 표를 입히지 않아 지금 그림과 완전히 같다(쓰는 쪽은 원본 썸네일을 그대로 쓴다).
    @Test func zeroColorDrawsNothing() throws {
        guard case .edited(let read) = PhotoEdit.read(#"{"v":1,"color":{"brightness":0,"warmth":0}}"#) else {
            Issue.record("풀리지 않음")
            return
        }
        #expect(!read.changesPicture)
        let image = try srgbImage(width: 1, height: 1, pixels: [[10, 20, 30]])
        #expect(colorEdit(["contrast": 0]).rendered(image) == nil)
        #expect(colorEdit([:]).normalizedJSON == nil)
    }

    @Test func colorOnlyEditIsDrawn() async throws {
        let repository = MockPhotoRepository(library: try .load())
        var photo = try await repository.photo(id: "photo-01")
        photo.editJson = #"{"v":1,"color":{"brightness":-60}}"#
        #expect(photo.drawsEdit)

        // 분석이 읽는 원본 썸네일은 그대로이고, 보이는 썸네일만 어두워진다. 크기는 같다.
        let original = try await repository.thumbnail(for: photo.id, size: .small)
        let shown = try await repository.editedThumbnail(for: photo.id, editJson: photo.editJson, size: .small)
        #expect(shown.size == original.size)
        let before = srgbPixels(of: try #require(original.cgImage))[0]
        let after = srgbPixels(of: try #require(shown.cgImage))[0]
        let darker: Int = after.reduce(0) { $0 + Int($1) }
        let lighter: Int = before.reduce(0) { $0 + Int($1) }
        #expect(darker < lighter - 30)
        let again = try await repository.thumbnail(for: photo.id, size: .small)
        let unchanged: [UInt8] = srgbPixels(of: try #require(again.cgImage))[0]
        #expect(unchanged == before)
    }

    /// 돌리기와 자르기 뒤에 색을 입힌다(1-4의 ⑤). 크기는 기하만 정한다.
    @Test func colorFollowsGeometry() throws {
        let image = try srgbImage(width: 4, height: 2, pixels: Array(repeating: [128, 128, 128], count: 8))
        var edit = colorEdit(["brightness": 50])
        edit.turns = 1
        let drawn = try #require(edit.rendered(image)?.cgImage)
        #expect(drawn.width == 2 && drawn.height == 4)
        // 밝기 50의 0.5는 0.5695, 8비트로 145다(문서 4-1-1의 예). 128/255는 0.5보다 조금 커서 146 안팎이다.
        #expect(within(srgbPixels(of: drawn)[3], [146, 146, 146], 2))
    }

    @Test func rulerForColorSnapsToZeroAndWholeNumbers() {
        #expect(EditRuler.Scale.color.snapped(1.9) == 0)
        #expect(EditRuler.Scale.color.snapped(-1.9) == 0)
        #expect(EditRuler.Scale.color.snapped(2) == 2)
        #expect(EditRuler.Scale.color.snapped(37.4) == 37)
        #expect(EditRuler.Scale.color.snapped(150) == 100)
        #expect(EditRuler.Scale.color.snapped(-150) == -100)
    }

    /// 표 만들기 시간. 시험의 기준이 아니라 기록이다. 결과는 로그의 "표 만들기"로 찾는다.
    @Test func measureTableBuild() throws {
        let clock = ContinuousClock()
        var times: [Duration] = []
        for value in 1...10 {
            // 캐시에 없는 값으로 매번 새로 만든다.
            let color = ["brightness": 50 + value, "saturation": -30, "warmth": 17]
            times.append(clock.measure { _ = PhotoColor.cube(color) })
        }
        let image = try srgbImage(width: 1600, height: 1200, pixels: Array(repeating: [120, 140, 160], count: 1600 * 1200))
        var draws: [Duration] = []
        for value in 1...6 {
            let color = ["contrast": 33 + value]
            _ = PhotoColor.cube(color)
            draws.append(clock.measure { _ = colorEdit(color).rendered(image) })
        }
        let text = { (list: [Duration]) in list.map { $0.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1))) } }
        print("표 만들기 10번: \(text(times)), 1600×1200 입히기 6번(표는 미리 만듦): \(text(draws))")
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PhotoEditColorSessionTests {
    /// 도구를 오가도(자르기의 돌리기, 반전, 비율) 색 값은 남고, 0으로 돌리면 키가 빠진다. 원래대로는 색도 지운다.
    @Test func colorSurvivesCropToolsAndRevertClears() async throws {
        let base = MockPhotoRepository(library: try .load())
        let session = try #require(PhotoEditSession(photo: try await base.photo(id: "photo-02"), editor: PhotoEditor(repository: base)))

        session.setColor(.saturation, -20)
        session.setColor(.brightness, 10)
        session.setColor(.shadows, 25)
        session.turn()
        session.flip()
        session.choose(.square, frame: CGSize(width: 3024, height: 4032))
        #expect(session.colorValue(.saturation) == -20)
        #expect(session.edit.normalizedJSON?.contains(#""color":{"brightness":10,"saturation":-20,"shadows":25}"#) == true)

        session.setColor(.shadows, 0)
        #expect(session.edit.color["shadows"] == nil)
        session.revert()
        #expect(session.edit.color.isEmpty && !session.hasChanges)
    }

    @Test func savesColor() async throws {
        let base = MockPhotoRepository(library: try .load())
        let session = try #require(PhotoEditSession(photo: try await base.photo(id: "photo-02"), editor: PhotoEditor(repository: base)))
        session.setColor(.warmth, 30)
        #expect(session.hasChanges)
        #expect(await session.save())
        let saved = try await base.photo(id: "photo-02")
        #expect(saved.editJson == #"{"v":1,"color":{"warmth":30}}"#)
        #expect(saved.editSummary == "색 보정")
    }
}

/// 색만 바꾼 사진도 확대, 위젯, 라이브 포토 영상이 같은 함수(`applied(to:pixels:)`)로 색을 입힌다.
@Suite(.timeLimit(.minutes(1)))
struct ColorEverywhereTests {
    private static let darker = #"{"v":1,"color":{"brightness":-60}}"#

    private func photo(editJson: String?) -> Photo {
        var photo = Photo.exported("photo", width: 400, height: 300)
        photo.editJson = editJson
        return photo
    }

    private func writeGray() throws -> URL {
        let image = try srgbImage(width: 400, height: 300, pixels: Array(repeating: [200, 200, 200], count: 400 * 300))
        let url = URL.temporaryDirectory.appending(path: "color-zoom-\(UUID().uuidString).jpg")
        try #require(image.jpegData(compressionQuality: 1)).write(to: url)
        return url
    }

    @Test func zoomedOriginalGetsColor() throws {
        let url = try writeGray()
        defer { try? FileManager.default.removeItem(at: url) }
        let edited = try #require(ZoomedOriginal.decode(url, photo: photo(editJson: Self.darker))?.cgImage)
        let original = try #require(ZoomedOriginal.decode(url, photo: photo(editJson: nil))?.cgImage)
        #expect(edited.width == 400 && edited.height == 300)
        // 200/255에 밝기 -60은 식으로 0.732, 8비트로 187이다.
        let expected = PhotoColor.apply(["brightness": -60], to: SIMD3(repeating: 200.0 / 255))
        let gray = UInt8((expected.x * 255).rounded())
        #expect(gray == 187)
        #expect(within(srgbPixels(of: edited)[0], [gray, gray, gray], 2))
        #expect(within(srgbPixels(of: original)[0], [200, 200, 200], 2))
    }

    @Test func widgetNameFollowsColor() {
        #expect(WidgetSupplier.thumbnailName(of: photo(editJson: Self.darker)) != WidgetSupplier.thumbnailName(of: "photo"))
        #expect(WidgetSupplier.thumbnailName(of: photo(editJson: #"{"v":1,"color":{"contrast":0}}"#)) == WidgetSupplier.thumbnailName(of: "photo"))
    }

    /// 색만 바꾼 라이브 포토도 편집 전 영상을 틀지 않는다. 영상이 없으면 틀지 않고 사진으로 돌아간다.
    @MainActor @Test func colorOnlyLivePhotoNeverPlaysOriginal() async throws {
        var ended = 0
        let coordinator = LiveVideoPlayer.Coordinator { ended += 1 }
        let player = AVPlayer()
        coordinator.start(player, url: URL.temporaryDirectory.appending(path: "missing-\(UUID().uuidString).mov"), editJson: Self.darker)
        #expect(player.currentItem == nil)
        for _ in 0..<200 where ended == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(ended == 1 && player.currentItem == nil)
        coordinator.stop()
    }
}

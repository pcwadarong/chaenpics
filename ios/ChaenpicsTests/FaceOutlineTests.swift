import CoreGraphics
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Chaenpics

struct FaceOutlineTests {
    private let square = CGSize(width: 400, height: 400)
    /// "이 얼굴 누구예요?" 줄의 칸 비율에 가깝다.
    private let tileAspect = 70.0 / 54.0

    @Test("가운데 얼굴일 때, 테두리가 칸 가운데에서 여유만큼 들어온 자리에 있어야 한다")
    func centeredFace() throws {
        let box = FaceBox(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        let crop = try #require(FaceCrop.rect(of: box, in: square, aspect: 1))
        let mark = try #require(FaceCrop.outline(of: box, in: square, crop: crop))
        #expect(mark.isClose(to: CGRect(x: 1.0 / 6, y: 1.0 / 6, width: 2.0 / 3, height: 2.0 / 3)))
    }

    @Test("얼굴이 사진 모서리에 있을 때, 테두리도 칸 가운데가 아니라 그 모서리 쪽에 있어야 한다")
    func cornerFace() throws {
        let size = CGSize(width: 400, height: 300)
        let topLeft = FaceBox(x: 0, y: 0, width: 0.1, height: 0.1)
        let crop = try #require(FaceCrop.rect(of: topLeft, in: size, aspect: 1))
        let mark = try #require(FaceCrop.outline(of: topLeft, in: size, crop: crop))
        #expect(mark.isClose(to: CGRect(x: 0, y: 0, width: 40.0 / 60, height: 30.0 / 60)))

        let bottomRight = FaceBox(x: 0.9, y: 0.9, width: 0.1, height: 0.1)
        let crop2 = try #require(FaceCrop.rect(of: bottomRight, in: size, aspect: 1))
        let mark2 = try #require(FaceCrop.outline(of: bottomRight, in: size, crop: crop2))
        #expect(abs(mark2.maxX - 1) < 1e-9 && abs(mark2.maxY - 1) < 1e-9)
    }

    @Test("얼굴이 아주 작아도, 칸에서 차지하는 비율은 큰 얼굴과 같아야 한다")
    func tinyFaceIsZoomed() throws {
        for side in [0.005, 0.02, 0.2] {
            let box = FaceBox(x: 0.5, y: 0.5, width: side, height: side)
            let crop = try #require(FaceCrop.rect(of: box, in: square, aspect: 1))
            let mark = try #require(FaceCrop.outline(of: box, in: square, crop: crop))
            #expect(abs(mark.width - 2.0 / 3) < 1e-9, "\(side)")
        }
    }

    @Test("얼굴이 칸보다 커서 잘렸을 때, 테두리는 칸 밖으로 나가지 않아야 한다")
    func bigFaceStaysInTile() throws {
        let size = CGSize(width: 400, height: 300)
        let box = FaceBox(x: 0, y: 0, width: 1, height: 1)
        let crop = try #require(FaceCrop.rect(of: box, in: size, aspect: 1))
        let mark = try #require(FaceCrop.outline(of: box, in: size, crop: crop))
        #expect(mark.isClose(to: CGRect(x: 0, y: 0, width: 1, height: 1)))
    }

    @Test("어떤 얼굴 위치와 칸 비율이어도, 테두리는 칸 안에 있고 얼굴 가운데를 감싸야 한다")
    func alwaysInsideTile() throws {
        let size = CGSize(width: 512, height: 384)
        let steps = [0, 0.05, 0.3, 0.6, 0.95]
        for x in steps {
            for y in steps {
                for side in [0.01, 0.2, 0.7] {
                    for aspect in [0.5, 1, tileAspect, 3] {
                        let box = FaceBox(x: x, y: y, width: side, height: side * 0.8)
                        let crop = try #require(FaceCrop.rect(of: box, in: size, aspect: aspect))
                        let mark = try #require(FaceCrop.outline(of: box, in: size, crop: crop))
                        #expect(CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: -1e-9, dy: -1e-9).contains(mark))
                        // 얼굴에서 사진 안에 든 부분의 가운데가 테두리 안에 있다.
                        let face = CGRect(
                            x: box.x * size.width, y: box.y * size.height,
                            width: box.width * size.width, height: box.height * size.height
                        ).intersection(CGRect(origin: .zero, size: size))
                        guard crop.contains(CGPoint(x: face.midX, y: face.midY)) else { continue }
                        let center = CGPoint(x: (face.midX - crop.minX) / crop.width, y: (face.midY - crop.minY) / crop.height)
                        #expect(mark.insetBy(dx: -1e-9, dy: -1e-9).contains(center), "\(box) \(aspect)")
                    }
                }
            }
        }
    }

    @Test("잘린 칸과 겹치지 않는 얼굴이면, 테두리가 없어야 한다")
    func noOutlineOutsideCrop() {
        let crop = CGRect(x: 0, y: 0, width: 100, height: 100)
        #expect(FaceCrop.outline(of: FaceBox(x: 0.5, y: 0.5, width: 0.1, height: 0.1), in: square, crop: crop) == nil)
        #expect(FaceCrop.outline(of: FaceBox(x: 0.1, y: 0.1, width: 0.1, height: 0.1), in: square, crop: .zero) == nil)
    }

    /// 얼굴 둘이 붙어 선 사진을 EXIF 방향마다 만든다. 계산(`SavedThumbnailSource`)이 읽은 그림에서 얼굴 자리를 찾고,
    /// 화면이 읽는 그림(`UIImage(contentsOfFile:)`, 서버 저장소의 썸네일)을 같은 비율로 잘라 테두리 자리에 그 얼굴의 색이 있는지 본다.
    /// 방향을 한쪽만 세우면 테두리가 옆 사람이나 빈 곳에 놓여, 다른 사람에게 이름이 붙는다.
    @Test(
        "사진이 옆으로 돌아가 있어도, 테두리는 찾은 그 얼굴 위에 있어야 한다",
        arguments: [CGImagePropertyOrientation.up, .down, .right, .left, .upMirrored, .leftMirrored]
    )
    func outlineLandsOnSameFaceForEveryOrientation(_ orientation: CGImagePropertyOrientation) async throws {
        let files = PhotoFileCache(directory: URL.temporaryDirectory.appending(path: "FaceOutline-\(UUID().uuidString)"))
        try files.prepare(.thumbSm)
        let url = files.url(of: "two-faces", sha256: testContentHash("two-faces"), .thumbSm)
        try Self.writeTwoFaces(to: url, orientation: orientation)

        let analyzed = try #require(try await SavedThumbnailSource(files: files) { testContentHash($0) }.image(for: "two-faces"))
        let shown = try #require(UIImage(contentsOfFile: url.path(percentEncoded: false)))
        #expect(CGSize(width: analyzed.width, height: analyzed.height) == shown.size)

        for face in [Paint.red, .blue] {
            let box = try #require(Pixels(analyzed).box(of: face))
            let crop = try #require(FaceCrop.rect(of: box, in: shown.size, aspect: tileAspect))
            let mark = try #require(FaceCrop.outline(of: box, in: shown.size, crop: crop))
            let tile = Pixels(Self.draw(shown, croppedTo: crop))
            // 테두리 안쪽 네 귀퉁이와 가운데가 모두 그 얼굴이다.
            for (u, v) in [(0.5, 0.5), (0.2, 0.2), (0.8, 0.2), (0.2, 0.8), (0.8, 0.8)] {
                let point = CGPoint(x: (mark.minX + mark.width * u) * crop.width, y: (mark.minY + mark.height * v) * crop.height)
                #expect(tile.paint(at: point) == face, "\(orientation) \(face) \(u),\(v)")
            }
        }
    }

    @Test("얼굴 칸은 편집이 있는 사진이어도 편집 없이 원본을 그려야 한다")
    func faceTileIgnoresEdits() throws {
        let repository = MockPhotoRepository(library: try MockLibrary.load())
        let tile = ThumbnailView(photoId: "p", repository: repository, face: nil, outlinesFace: true)
        #expect(tile.editJson == nil)
    }

    // MARK: 시험 그림

    enum Paint: Equatable { case red, blue, other }

    /// 회색 바탕(300×200)에 빨간 얼굴과 파란 얼굴을 3px 사이를 두고 붙여 그린다. 잘린 칸에 옆 얼굴이 걸쳐 들어온다.
    private static func writeTwoFaces(to url: URL, orientation: CGImagePropertyOrientation) throws {
        let width = 300, height = 200
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 40, y: 60, width: 40, height: 50))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 83, y: 70, width: 30, height: 36))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyOrientation: orientation.rawValue,
            kCGImageDestinationLossyCompressionQuality: 1.0,
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    /// `FaceImage`처럼 세운 그림에서 `crop`만 1배로 그린다.
    private static func draw(_ image: UIImage, croppedTo crop: CGRect) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: crop.size, format: format).image { _ in
            image.draw(in: CGRect(x: -crop.minX, y: -crop.minY, width: image.size.width, height: image.size.height))
        }.cgImage!
    }

    private struct Pixels {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        init(_ image: CGImage) {
            let width = image.width, height = image.height
            self.width = width
            self.height = height
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            bytes.withUnsafeMutableBytes { buffer in
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                )
                context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            self.bytes = bytes
        }

        /// 위에서부터 센 좌표의 색.
        func paint(at point: CGPoint) -> Paint {
            let x = min(max(Int(point.x), 0), width - 1), y = min(max(Int(point.y), 0), height - 1)
            let i = (y * width + x) * 4
            let (r, g, b) = (bytes[i], bytes[i + 1], bytes[i + 2])
            if r > 180, g < 90, b < 90 { return .red }
            if b > 180, r < 90, g < 90 { return .blue }
            return .other
        }

        /// 그 색이 칠해진 곳을 감싸는 얼굴 위치. 얼굴 찾기가 내놓는 모양(왼쪽 위 원점, 0~1)이다.
        func box(of face: Paint) -> FaceBox? {
            var minX = width, minY = height, maxX = -1, maxY = -1
            for y in 0..<height {
                for x in 0..<width where paint(at: CGPoint(x: x, y: y)) == face {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            guard maxX >= minX else { return nil }
            return FaceBox(
                x: Double(minX) / Double(width), y: Double(minY) / Double(height),
                width: Double(maxX - minX + 1) / Double(width), height: Double(maxY - minY + 1) / Double(height)
            )
        }
    }
}

private extension CGRect {
    func isClose(to other: CGRect) -> Bool {
        [minX - other.minX, minY - other.minY, width - other.width, height - other.height].allSatisfy { abs($0) < 1e-9 }
    }
}

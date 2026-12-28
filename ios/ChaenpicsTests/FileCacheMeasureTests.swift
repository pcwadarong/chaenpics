import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

/// docs/CACHING.md 9절 8번의 전과 후를 잰다. 고친 앞의 코드에서도 돌도록 그때도 있던 것만 쓴다.
/// 값은 `MEASURE`로 시작하는 줄로 찍고, 판정은 하지 않는다(판정은 `FileCachePolicyTests`가 한다).
/// 사진 id와 해시를 돌릴 때마다 새로 만들어, 앞에서 받아 둔 파일이 결과를 바꾸지 않게 한다.
@MainActor @Suite(.serialized, .timeLimit(.minutes(2)))
struct FileCacheMeasureTests {
    /// 사진 번호마다 다른 색. 스크린샷에서 칸마다 제 그림이 들어갔는지 본다.
    nonisolated private static func jpeg(_ index: Int) -> Data {
        let color = UIColor(hue: CGFloat(index % 12) / 12, saturation: 0.6, brightness: 0.9, alpha: 1)
        return UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).jpegData(withCompressionQuality: 0.8) { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    /// 서버 주소는 서명된 R2 주소로 넘기고, R2는 `delay`만큼 기다렸다가 그림을 준다.
    nonisolated private static func server(delay: Duration = .zero) -> String {
        FakeServer.start { request in
            guard request.url!.host()!.hasPrefix("r2.") else {
                return .redirect(to: URL(string: "http://r2.\(request.url!.host()!)/bucket/\(request.url!.path())")!)
            }
            // `/bucket/photos/m{run}-{번호}/thumb_sm`
            let id = request.url!.pathComponents.dropLast().last ?? ""
            let index = Int(id.split(separator: "-").last ?? "") ?? 0
            return .later {
                try? await Task.sleep(for: delay)
                return .file(200, contentType: "image/jpeg", Self.jpeg(index))
            }
        }
    }

    /// 창을 그려 `/tmp/file-cache/shots`에 남긴다. 고치기 전 코드의 작업 폴더(`fc-baseline`)에서 돌면 이름에 before를 붙인다.
    private static func saveShot(_ window: UIWindow, _ name: String, file: String = #filePath) {
        let label = file.contains("fc-baseline") ? "before" : "after"
        let directory = URL(filePath: "/tmp/file-cache/shots")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        try? image.pngData()?.write(to: directory.appending(path: "\(name)-\(label).png"))
    }

    private static func photos(_ count: Int) throws -> [Photo] {
        let template = try #require(try MockLibrary.load().photos.first { $0.id == "photo-01" })
        let run = UUID().uuidString.prefix(8).lowercased()
        return try (0..<count).map { index in
            try template.changing(id: "m\(run)-\(index)", ["sha256": "\(run)\(String(format: "%08x", index))", "editJson": nil])
        }
    }

    private static func count(_ host: String, _ suffix: String) -> Int {
        FakeServer.requests(host).filter { !$0.url!.host()!.hasPrefix("r2.") && $0.url!.path().hasSuffix(suffix) }.count
    }

    private static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func zoomSamePhotoThreeTimes() async throws {
        let host = Self.server()
        let photo = try #require(try Self.photos(1).first)
        let zoom = ZoomedOriginal(repository: makeRepository(host: host))
        for _ in 0..<3 {
            zoom.load(photo)
            try await Self.waitUntil { zoom.image(of: photo.id, editJson: photo.editJson) != nil }
            zoom.release()
        }
        print("MEASURE zoom: 같은 사진을 세 번 확대할 때 원본 받기 \(Self.count(host, "/original"))번")
    }

    /// 사진 열두 장을 0.06초마다 한 장씩 넘겼다가 같은 빠르기로 되돌아온다. R2는 0.08초 걸린다.
    /// "기다림"은 넘긴 순간에 그 사진의 큰 썸네일이 아직 없던 장 수다.
    @Test func pageThroughTwelvePhotos() async throws {
        let host = Self.server(delay: .milliseconds(80))
        let ids = try Self.photos(12).map(\.id)
        let thumbnails = LargeThumbnails(repository: makeRepository(host: host))
        var waits = 0
        for id in ids + ids.reversed() {
            thumbnails.show(id, in: ids)
            if case .loaded = thumbnails.images[id] {} else { waits += 1 }
            try await Task.sleep(for: .milliseconds(60))
        }
        try await Task.sleep(for: .milliseconds(300))
        print("MEASURE page: 열두 장을 넘겼다 돌아올 때 큰 썸네일 받기 \(Self.count(host, "/thumb_lg"))번, 기다림 \(waits)장")
    }

    /// 사진 900장 그리드(한 줄에 세 칸)를 천천히 열 화면 내렸다가 올라오고, 다시 한 번에 스무 화면을 빠르게 지나간다.
    @Test func scrollTheGrid() async throws {
        let host = Self.server(delay: .milliseconds(30))
        let photos = try Self.photos(900)
        let defaults = try #require(UserDefaults(suiteName: "FileCacheMeasure-\(UUID().uuidString)"))
        let screen = try HostedScreen(
            ScrollView { PhotoGrid(photos: photos, repository: makeRepository(host: host), editCount: 0) { _ in } }
                .defaultAppStorage(defaults)
        )
        var scroll: UIScrollView?
        try await Self.waitUntil {
            scroll = screen.window.descendant(UIScrollView.self)
            return scroll.map { $0.contentSize.height > $0.bounds.height * 20 } ?? false
        }
        let view = try #require(scroll)
        try await Task.sleep(for: .milliseconds(500))
        Self.saveShot(screen.window, "grid-open")
        let first = Self.count(host, "/thumb_sm")
        let height = view.bounds.height

        for step in 1...40 {
            view.contentOffset.y = height * CGFloat(step) / 4
            try await Task.sleep(for: .milliseconds(50))
        }
        for step in (0..<40).reversed() {
            view.contentOffset.y = height * CGFloat(step) / 4
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(500))
        Self.saveShot(screen.window, "grid-back-to-top")
        let slow = Self.count(host, "/thumb_sm") - first

        for step in 1...20 {
            view.contentOffset.y = height * CGFloat(step)
            try await Task.sleep(for: .milliseconds(16))
        }
        try await Task.sleep(for: .milliseconds(800))
        Self.saveShot(screen.window, "grid-after-fast-scroll")
        let fast = Self.count(host, "/thumb_sm") - first - slow
        print("MEASURE grid: 처음 화면 \(first)번, 천천히 열 화면 내렸다 올라오기 \(slow)번, 한 번에 스무 화면 \(fast)번")
    }
}

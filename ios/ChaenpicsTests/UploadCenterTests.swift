import Foundation
import Testing
import UIKit
@testable import Chaenpics

/// 앞뒤 상태를 테스트가 정하는 앱.
@MainActor
private final class FakeLifecycle: UploadCenter.Lifecycle {
    var state: UIApplication.State
    private(set) var expirations: [UIBackgroundTaskIdentifier: @MainActor () -> Void] = [:]
    private(set) var ended: [UIBackgroundTaskIdentifier] = []
    private var next = 1

    init(_ state: UIApplication.State) { self.state = state }

    func beginBackgroundTask(expiration: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier {
        let id = UIBackgroundTaskIdentifier(rawValue: next)
        next += 1
        expirations[id] = expiration
        return id
    }

    func endBackgroundTask(_ id: UIBackgroundTaskIdentifier) { ended.append(id) }

    func expire() { for (_, handler) in expirations { handler() } }
}

@MainActor
@Suite(.serialized)
struct UploadCenterTests {
    private let directory = URL.temporaryDirectory.appending(path: "upload-center-\(UUID().uuidString)", directoryHint: .isDirectory)
    /// 세션 이름이 겹치지 않게 테스트마다 새로. PUT은 가짜 서버로 가서 이 세션은 쓰지 않는다.
    private let uploads = BackgroundUploads(identifier: "test-center-\(UUID().uuidString)", wifiOnly: { false })

    private func photo(_ id: String, _ seed: Int) -> MockPhotoLibrary.Item {
        MockPhotoLibrary.Item(
            asset: LibraryAsset(id: id, kind: .photo, takenAt: .now, width: 64, height: 48, duration: nil),
            files: [(LibraryResource(role: .original, fileName: "IMG_\(id).JPG", uti: "public.jpeg"),
                     imageData(.jpeg, width: 100 + seed, height: 80, hasLocation: false))]
        )
    }

    /// a1은 사진 앱에서 꺼내지 못하고 a2는 올라가는 큐.
    private func center(_ lifecycle: FakeLifecycle, isSignedIn: @escaping @MainActor () -> Bool = { true }) async throws -> UploadCenter {
        let items = [photo("a1", 1), photo("a2", 2)]
        let library = MockPhotoLibrary(items)
        await library.makeUnreadable(.original, of: "a1")
        let queue = UploadQueue(directory: directory, library: library, server: FakeUploadServer())
        try await queue.open()
        try await queue.add(items.map(\.asset))
        return UploadCenter(queue: queue, uploads: uploads, lifecycle: lifecycle, isSignedIn: isSignedIn)
    }

    private func states(_ center: UploadCenter) async -> [String: UploadItem.State] {
        Dictionary(uniqueKeysWithValues: await center.queue.items.map { ($0.id, $0.state) })
    }

    private func isRecorded(_ state: UploadItem.State?) -> Bool {
        if case .recorded = state { true } else { false }
    }

    @Test("로그아웃돼 있으면 resume이 돌지 않아 사진이 그대로 기다리고, 로그인한 뒤 resume하면 올라간다")
    func signedOutDoesNotRun() async throws {
        var signedIn = false
        let center = try await center(FakeLifecycle(.active), isSignedIn: { signedIn })

        center.resume()
        await center.waitUntilIdle()
        #expect(await states(center).values.allSatisfy { $0 == .waiting })

        signedIn = true
        center.resume()
        await center.waitUntilIdle()
        #expect(isRecorded(await states(center)["a2"]))
    }

    @Test("앱이 막 뜰 때(inactive)는 앞에 있는 것이라, 꺼내지 못한 사진은 실패로 남고 뒤 사진은 올라가야 한다")
    func launchingIsForeground() async throws {
        let lifecycle = FakeLifecycle(.inactive)
        let center = try await center(lifecycle)

        center.resume()
        await center.waitUntilIdle()

        let states = await states(center)
        #expect(states["a1"] == .failed(.libraryUnreadable, prepared: nil))
        #expect(isRecorded(states["a2"]), "\(String(describing: states["a2"]))")
    }

    @Test("앞에서 시작한 run도 뒤로 간 뒤에 꺼내지 못하면 실패로 남기지 않고 기다림으로 두고, 뒤 사진은 올려야 한다")
    func movedToBackgroundDefers() async throws {
        let lifecycle = FakeLifecycle(.active)
        let center = try await center(lifecycle)

        center.resume()
        // run은 아직 시작 전이다. 첫 사진을 꺼내기 전에 앱이 뒤로 간다.
        lifecycle.state = .background
        await center.waitUntilIdle()

        let states = await states(center)
        #expect(states["a1"] == .waiting)
        #expect(isRecorded(states["a2"]), "\(String(describing: states["a2"]))")
    }

    @Test("뒤에서 멈춘 run은 앱이 앞으로 오면 이어 가서 실패한 것만 남기고 뒤 사진을 올려야 한다")
    func resumesWhenActive() async throws {
        let lifecycle = FakeLifecycle(.background)
        let center = try await center(lifecycle)

        center.resume()
        // 도는 중에 앞으로 와 didBecomeActive가 resume을 부른다.
        lifecycle.state = .active
        center.resume()
        await center.waitUntilIdle()

        let states = await states(center)
        #expect(states["a1"] == .failed(.libraryUnreadable, prepared: nil))
        #expect(isRecorded(states["a2"]))
    }

    @Test("백그라운드 시간이 끝나면 run을 멈추고 그 시간을 바로 돌려줘야 한다")
    func expirationEndsTaskAtOnce() async throws {
        let lifecycle = FakeLifecycle(.background)
        let center = try await center(lifecycle)

        center.resume()
        lifecycle.expire()

        #expect(lifecycle.ended.count == 1, "만료 핸들러 안에서 끝내야 iOS가 앱을 죽이지 않는다")
        await center.waitUntilIdle()
        #expect(lifecycle.ended.count == 1, "run이 끝날 때 한 번 더 끝내지 않는다")
    }

    @Test("앞으로 온 뒤에 백그라운드 시간 만료가 늦게 와도 run을 다시 돌아 남은 사진을 올려야 한다")
    func lateExpirationInForegroundRunsAgain() async throws {
        let lifecycle = FakeLifecycle(.background)
        let center = try await center(lifecycle)

        center.resume()
        // didBecomeActive가 먼저 처리되고 만료 핸들러가 뒤에 온다.
        lifecycle.state = .active
        center.resume()
        lifecycle.expire()
        await center.waitUntilIdle()

        let states = await states(center)
        #expect(states["a1"] == .failed(.libraryUnreadable, prepared: nil))
        #expect(isRecorded(states["a2"]), "\(String(describing: states["a2"]))")
    }

    @Test("뒤에서 만료되면 다시 돌지 않고 사진을 그대로 남겨야 한다")
    func expirationInBackgroundStops() async throws {
        let lifecycle = FakeLifecycle(.background)
        let center = try await center(lifecycle)

        center.resume()
        center.resume()
        lifecycle.expire()
        await center.waitUntilIdle()

        #expect(await states(center) == ["a1": .waiting, "a2": .waiting])
    }

    // 단위 테스트는 앱이 다 뜬 뒤에 돌아 `UIApplication.shared`가 늘 있다. 그래서 앱 시작 때만 nil인 것을 아래 둘로 나눠 본다.

    @Test("진짜 앱의 앞뒤 상태는 만들 때가 아니라 쓸 때 앱을 읽어야 한다(만드는 때는 앱이 아직 없다)")
    func applicationIsReadWhenUsed() {
        final class Reads { var count = 0 }
        let reads = Reads()
        let lifecycle = ApplicationLifecycle {
            reads.count += 1
            return UIApplication.shared
        }
        #expect(reads.count == 0)

        _ = lifecycle.state
        let id = lifecycle.beginBackgroundTask {}
        lifecycle.endBackgroundTask(id)

        #expect(reads.count == 3)
    }

    @Test("lifecycle을 넘기지 않은 센터(앱이 쓰는 모양)도 진짜 앱으로 사진을 올리고 백그라운드 시간을 돌려줘야 한다")
    func defaultLifecycleRuns() async throws {
        let items = [photo("a1", 1)]
        let queue = UploadQueue(directory: directory, library: MockPhotoLibrary(items), server: FakeUploadServer())
        try await queue.open()
        try await queue.add(items.map(\.asset))
        let center = UploadCenter(queue: queue, uploads: uploads)

        center.resume()
        await center.waitUntilIdle()

        #expect(isRecorded(await states(center)["a1"]))
    }
}

import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

/// 날짜마다 장 수가 크게 다른 폴더를 끝까지 내릴 때 화면이 멈추지 않는지.
/// 멈추면 메인 스레드가 돌아오지 않아 시간 제한으로 실패한다.
@MainActor
struct PhotoGridScrollTests {
    private let library: MockLibrary

    init() throws { library = try .load() }

    /// 날짜마다 `days`의 장 수만큼 사진을 넣은 폴더를 띄운다. 넣은 사진은 폴더에 원래 있던 사진보다 새것이라 위에 온다.
    /// 장소 이름은 "[날짜-순서]"다. `stack`의 사진은 한 칸으로 겹친 묶음이 되고, 순서가 `favoriteOrders`에 든 사진은 즐겨찾기다.
    private func folder(
        _ id: Folder.ID = "folder-inbox", days: [Int], keepingOthers: Bool = false,
        stack: [Photo.ID] = [], favoriteOrders: Set<Int> = [], typeSize: DynamicTypeSize? = nil,
        defaults: UserDefaults = Self.untouchedDefaults
    ) async throws -> (screen: HostedScreen, scroll: UIScrollView, editor: PhotoEditor, repository: MockPhotoRepository) {
        var library = stack.isEmpty ? library : try Self.library(stacking: stack)
        let template = try #require(library.photos.first { $0.id == "photo-01" })
        let added = try days.enumerated().flatMap { day, count in
            try (0..<count).map { order in
                let takenAt = template.takenAtOriginal.addingTimeInterval(Double(200 * 86_400 - day * 86_400 - order * 60))
                let values: [String: Any?] = [
                    "folderId": id,
                    "placeName": "[\(day)-\(order)]",
                    "favorite": favoriteOrders.contains(order),
                    "takenAtOriginal": takenAt.timeIntervalSinceReferenceDate,
                ]
                return try template.changing(id: "day\(day)-\(order)", values)
            }
        }
        library.photos = (keepingOthers ? library.photos : []) + added
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let view = FolderScreen(
            folder: try #require(library.folders.first { $0.id == id }), parents: [], repository: repository,
            editor: editor, open: { _ in }
        )
        // 그리드만 본다. 막대의 제목과 버튼은 칸 자리 계산에 끼지 않게 스택 없이 띄운다.
        // 칸 크기 단계는 앱의 설정을 읽지 않고 시험마다 정한 곳에 둔다. 그래야 세 칸으로 시작한다.
        let stored = view.defaultAppStorage(defaults)
        let screen = try typeSize.map { try HostedScreen(stored.environment(\.dynamicTypeSize, $0)) } ?? HostedScreen(stored)
        try await waitUntil { !self.shownCells(on: screen).isEmpty }
        try await waitUntil { screen.window.descendant(SelectGestureArea.Area.self)?.pan.view != nil }
        let area = try #require(screen.window.descendant(SelectGestureArea.Area.self))
        return (screen, try #require(area.pan.view as? UIScrollView), editor, repository)
    }

    /// 아무 시험도 쓰지 않는 설정. 칸 크기 단계가 처음 값(세 칸)이다.
    private static let untouchedDefaults = UserDefaults(suiteName: "PhotoGridScrollTests.untouched") ?? .standard

    /// 목데이터에 `photos`를 겹친 묶음 하나를 더한다. 묶음 정보는 `MockLibrary`에서 바꿀 수 없어 JSON으로 다시 읽는다.
    private static func library(stacking photos: [Photo.ID]) throws -> MockLibrary {
        let url = try #require(Bundle.main.url(forResource: "library", withExtension: "json"))
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let groups = json["similar_groups"] as? [[String: Any]] ?? []
        let members = json["similar_members"] as? [[String: Any]] ?? []
        json["similar_groups"] = groups + [["id": "group-test", "stacked": true, "cover_photo_id": photos[0]]]
        json["similar_members"] = members + photos.map { ["group_id": "group-test", "photo_id": $0, "distance": 0.0, "keep": false] }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(MockLibrary.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// 칸마다 (날짜, 순서)와 화면 위 자리.
    private struct Place: Hashable { let day: Int, order: Int }

    private func shownCells(on screen: HostedScreen) -> [Place: CGRect] {
        var cells: [Place: CGRect] = [:]
        // 머리글에도 장소 이름이 들어 있어 뺀다.
        for element in screen.elements where !element.accessibilityTraits.contains(.header) {
            guard let match = element.accessibilityLabel?.firstMatch(of: /\[(\d+)-(\d+)\]/),
                  let day = Int(match.1), let order = Int(match.2) else { continue }
            cells[Place(day: day, order: order)] = element.accessibilityFrame
        }
        return cells
    }

    /// 날짜마다 칸이 세 열 격자에 놓였는지, 화면 안에 있어야 할 칸이 빠지지 않았는지, 칸끼리 겹치지 않는지 본다.
    /// `days`는 지금 칸 수다. 겹친 묶음은 한 칸으로 센다.
    private func checkCells(_ days: [Int], on screen: HostedScreen, scroll: UIScrollView, _ tag: String) {
        let cells = shownCells(on: screen)
        let window = scroll.convert(scroll.bounds, to: nil)
        let inside = CGRect(
            x: window.minX, y: window.minY + scroll.adjustedContentInset.top + 4,
            width: window.width, height: window.height - scroll.adjustedContentInset.top - scroll.adjustedContentInset.bottom - 120
        )
        #expect(cells.values.contains { $0.intersects(inside) }, "\(tag): 화면 안에 칸이 하나도 없다")
        let stride = CGSize(width: (scroll.bounds.width - 4) / 3 + 2, height: PhotoGrid.cellSize(gridWidth: scroll.bounds.width, columns: 3).height + 2)
        for (day, count) in days.enumerated() {
            guard let anchor = (0..<count).first(where: { cells[Place(day: day, order: $0)] != nil }),
                  let anchorFrame = cells[Place(day: day, order: anchor)] else { continue }
            for order in 0..<count {
                let expected = anchorFrame.offsetBy(
                    dx: CGFloat(order % 3 - anchor % 3) * stride.width,
                    dy: CGFloat(order / 3 - anchor / 3) * stride.height
                )
                if let frame = cells[Place(day: day, order: order)] {
                    #expect(abs(frame.minX - expected.minX) < 1 && abs(frame.minY - expected.minY) < 1,
                            "\(tag): [\(day)-\(order)]이 제자리가 아니다 \(frame) 예상 \(expected)")
                } else if inside.contains(expected) {
                    Issue.record("\(tag): 화면 안에 있어야 할 [\(day)-\(order)]이 없다")
                }
            }
        }
        let frames = Array(cells.values)
        let headers = screen.elements.filter { $0.accessibilityTraits.contains(.header) }.map(\.accessibilityFrame)
        for (index, frame) in frames.enumerated() {
            let others = frames[(index + 1)...] + headers
            #expect(!others.contains { $0.insetBy(dx: 1, dy: 1).intersects(frame.insetBy(dx: 1, dy: 1)) }, "\(tag): \(frame)에 겹친 것이 있다")
        }
    }

    private func move(_ scroll: UIScrollView, to wanted: CGFloat) async throws {
        while true {
            let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            let offset = max(-scroll.adjustedContentInset.top, min(wanted, bottom))
            if abs(scroll.contentOffset.y - offset) <= 1 { break }
            scroll.contentOffset.y += max(-60, min(60, offset - scroll.contentOffset.y))
            try await Task.sleep(for: .milliseconds(16))
        }
        try await Task.sleep(for: .milliseconds(250))
    }

    /// 손가락을 놓은 뒤처럼 점점 느려지며 끝까지 내렸다가 맨 위로 돌아온다. 한 번에 옮기면 사이의 날짜가 화면에 나오지 않는다.
    private func scrollToEndAndBack(_ scroll: UIScrollView, reading screen: HostedScreen?) async throws {
        func glide(to wanted: CGFloat) async throws {
            while true {
                let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
                let left = max(-scroll.adjustedContentInset.top, min(wanted, bottom)) - scroll.contentOffset.y
                if abs(left) <= 0.5 { return }
                scroll.contentOffset.y += left < 0 ? max(-60, min(-0.5, left * 0.12)) : min(60, max(0.5, left * 0.12))
                try await Task.sleep(for: .milliseconds(8))
            }
        }
        try await glide(to: .greatestFiniteMagnitude)
        if let screen { _ = screen.elements.count }
        try await Task.sleep(for: .milliseconds(250))
        try await glide(to: -.greatestFiniteMagnitude)
        if let screen { _ = screen.elements.count }
    }

    @Test("한 줄짜리 날짜 사이에 긴 날짜가 낀 폴더를 끝까지 내렸을 때, 화면이 멈추지 않아야 한다", .timeLimit(.minutes(1)), arguments: [45, 91])
    func scrollPastLongDay(count: Int) async throws {
        let (screen, scroll, _, _) = try await folder(days: [3, count, 6])
        try await scrollToEndAndBack(scroll, reading: nil)
        #expect(!screen.elements.isEmpty)
    }

    @Test("여섯 장인 날과 한 장인 날이 섞인 폴더를 접근성 요소를 읽으며 끝까지 내렸을 때, 화면이 멈추지 않아야 한다", .timeLimit(.minutes(1)))
    func scrollWhileReadingAccessibility() async throws {
        let (screen, scroll, _, _) = try await folder("folder-blog", days: (0..<14).map { $0 == 2 ? 1 : 6 }, keepingOthers: true)
        try await scrollToEndAndBack(scroll, reading: screen)
        #expect(!screen.elements.isEmpty)
    }

    private static let mixedDays = [3, 1, 45, 2, 6, 4, 3, 3, 3, 3, 3, 3]

    @Test("아주 큰 글자로 연 폴더를 오르내릴 때, 앱이 죽지 않고 칸이 제자리에 있어야 한다", .timeLimit(.minutes(1)), arguments: [DynamicTypeSize.large, .accessibility3])
    func scrollsAtTypeSize(_ size: DynamicTypeSize) async throws {
        let (screen, scroll, _, _) = try await folder(days: Self.mixedDays, typeSize: size)
        for target in [600.0, 2_000, 100_000, 1_200, -1_000] {
            try await move(scroll, to: target)
            checkCells(Self.mixedDays, on: screen, scroll: scroll, "\(size) \(target)")
        }
    }

    @Test("보는 중에 글자 크기를 아주 크게 했다가 줄였을 때, 앱이 죽지 않고 칸이 제자리에 있어야 한다", .timeLimit(.minutes(1)))
    func changesTypeSize() async throws {
        let (screen, scroll, _, _) = try await folder(days: Self.mixedDays)
        try await move(scroll, to: 1_500)
        let host = try #require(screen.window.rootViewController)
        host.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraLarge
        try await Task.sleep(for: .milliseconds(600))
        checkCells(Self.mixedDays, on: screen, scroll: scroll, "키운 뒤")
        for target in [100_000.0, -1_000] {
            try await move(scroll, to: target)
            checkCells(Self.mixedDays, on: screen, scroll: scroll, "키운 뒤 \(target)")
        }
        host.traitOverrides.preferredContentSizeCategory = .small
        try await Task.sleep(for: .milliseconds(600))
        try await move(scroll, to: 100_000)
        checkCells(Self.mixedDays, on: screen, scroll: scroll, "줄인 뒤 끝")
    }

    /// 그릴 범위를 잡은 뒤 조금 올려, 범위를 잡을 때 기준으로 삼은 날짜보다 위의 묶음이 화면에 오게 한다.
    @Test("보던 날짜 위쪽의 묶음을 펼쳤을 때, 화면 안의 칸이 그려져 있어야 한다", .timeLimit(.minutes(1)))
    func expandsStackAbove() async throws {
        let days = Array(repeating: 3, count: 5) + [45] + Array(repeating: 3, count: 30)
        let (screen, scroll, _, _) = try await folder(days: days, stack: (0..<45).map { "day5-\($0)" })
        let collapsed = { screen.elements.first { $0.accessibilityLabel?.hasPrefix("묶음 45장") == true } }
        let label = try #require(collapsed())
        let stackY = label.accessibilityFrame.minY - scroll.convert(scroll.bounds, to: nil).minY + scroll.contentOffset.y
        try await move(scroll, to: 4_000)
        scroll.contentOffset.y = stackY + 400
        try await Task.sleep(for: .milliseconds(300))
        try await move(scroll, to: stackY + 50)
        #expect(try #require(collapsed()).accessibilityActivate())
        try await Task.sleep(for: .milliseconds(600))
        checkCells(days, on: screen, scroll: scroll, "펼친 뒤")
        try await move(scroll, to: stackY + 2_000)
        checkCells(days, on: screen, scroll: scroll, "펼친 뒤 내려서")
    }

    /// 거른 뒤에도 내용이 보던 높이보다 길어서 스크롤이 끝에 걸리지 않게, 날짜마다 절반을 즐겨찾기로 둔다.
    @Test("한참 내린 채 즐겨찾기로 거르고 다시 풀었을 때, 화면 안의 칸이 그려져 있어야 한다", .timeLimit(.minutes(1)))
    func filtersWhileScrolled() async throws {
        let days = Array(repeating: 6, count: 40)
        let (screen, scroll, _, _) = try await folder(days: days, favoriteOrders: [0, 1, 2])
        try await move(scroll, to: 5_000)
        try await screen.tap("즐겨찾기")
        try await Task.sleep(for: .milliseconds(600))
        checkCells(Array(repeating: 3, count: 40), on: screen, scroll: scroll, "거른 뒤")
        try await screen.tap("전체")
        try await Task.sleep(for: .milliseconds(600))
        checkCells(days, on: screen, scroll: scroll, "푼 뒤")
    }

    @Test("보던 날짜 위로 화면 두 개 넘게 줄이 늘었을 때, 보던 사진이 제자리에 있어야 한다", .timeLimit(.minutes(1)))
    func keepsPlaceAfterLongShiftAbove() async throws {
        let (screen, scroll, editor, repository) = try await folder(days: [3, 6, 90])
        // 첫 날짜 한 줄, 둘째 날짜 두 줄을 지나 셋째 날짜로 열 줄 들어간다.
        scroll.contentOffset.y += CGFloat(1 + 2 + 10) * 128
        try await Task.sleep(for: .milliseconds(300))
        let watched = "[2-36]"
        let before = try await screen.find(cell: watched).accessibilityFrame.minY

        // 셋째 날짜의 아래쪽 45장(15줄)을 첫 날짜로 옮긴다. 보던 줄 위로 15줄이 생기고, 보던 날짜는 아래가 짧아진다.
        let firstDay = try await repository.photo(id: "day0-0").localClock
        var moving: [Photo] = []
        for order in 45..<90 { moving.append(try await repository.photo(id: "day2-\(order)")) }
        #expect(await BatchForm(target: BatchTarget(action: .day(firstDay), photos: moving), editor: editor).save())
        try await Task.sleep(for: .milliseconds(500))

        let after = try await screen.find(cell: watched).accessibilityFrame.minY
        #expect(abs(after - before) < 1, "보던 사진이 \(before)에서 \(after)로 밀렸다")
    }

    /// 묶음을 펼치거나 거르면 그릴 범위를 보이는 영역에서 새로 잡는다. 그 뒤 스크롤하지 않은 채
    /// 셋째 날짜의 사진 120장(40줄)을 첫 날짜로 옮겨, 보던 줄 위로 화면 몇 개만큼 줄이 생기게 한다.
    @Test("펼치거나 거른 뒤 스크롤하지 않고 보던 날짜 위로 줄이 많이 늘었을 때, 보던 사진이 제자리에 있어야 한다",
          .timeLimit(.minutes(1)), arguments: [Rearrange.expand, .filter])
    func keepsPlaceAfterRearrangeThenEdit(_ rearrange: Rearrange) async throws {
        let days = [3, 6, 150]
        let (screen, scroll, editor, repository) = switch rearrange {
        case .expand: try await folder(days: days, stack: (0..<6).map { "day1-\($0)" })
        // 날짜마다 한 장만 빼고 즐겨찾기라, 거르면 칸 수가 바뀐다.
        case .filter: try await folder(days: days, favoriteOrders: Set(0..<150).subtracting([1]))
        }
        scroll.contentOffset.y += 4 * 128
        try await Task.sleep(for: .milliseconds(300))
        switch rearrange {
        case .expand:
            let stack = try #require(screen.elements.first { $0.accessibilityLabel?.hasPrefix("묶음 6장") == true })
            #expect(stack.accessibilityActivate())
        case .filter:
            try await screen.tap("즐겨찾기")
        }
        try await Task.sleep(for: .milliseconds(500))

        // 옮기지 않는 셋째 날짜 앞쪽 30장 가운데 화면 가운데쯤 보이는 칸을 본다.
        let window = scroll.convert(scroll.bounds, to: nil)
        let watched = try #require(
            shownCells(on: screen).filter { $0.key.day == 2 && $0.key.order < 30 && window.insetBy(dx: 0, dy: 150).contains($0.value) }
                .min { $0.key.order < $1.key.order }
        )
        let firstDay = try await repository.photo(id: "day0-0").localClock
        var moving: [Photo] = []
        for order in 30..<150 { moving.append(try await repository.photo(id: "day2-\(order)")) }
        #expect(await BatchForm(target: BatchTarget(action: .day(firstDay), photos: moving), editor: editor).save())
        try await Task.sleep(for: .milliseconds(600))

        let after = shownCells(on: screen)[watched.key]
        #expect(after.map { abs($0.minY - watched.value.minY) < 1 } == true,
                "보던 [2-\(watched.key.order)]이 \(watched.value.minY)에서 \(String(describing: after?.minY))로 밀렸다")
        #expect(shownCells(on: screen).values.contains { $0.intersects(window) }, "바꾼 뒤 화면 안에 칸이 하나도 없다")
    }

    enum Rearrange: CustomTestStringConvertible {
        case expand, filter
        var testDescription: String { self == .expand ? "펼치기" : "거르기" }
    }

    @Test("두 손가락으로 벌리고 오므릴 때, 벌리는 중에 단계가 바뀌고 손가락 밑에 있던 사진이 그 자리에 남아야 한다", .timeLimit(.minutes(1)))
    func pinchKeepsPhotoUnderFingers() async throws {
        let suite = "PhotoGridScrollTests.pinch.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // 열 칸에서도 손가락 밑의 사진을 위로 끌어올릴 만큼 길어야 스크롤 끝에 막히지 않는다.
        let (screen, scroll, _, _) = try await folder(days: Self.mixedDays + Array(repeating: 7, count: 200), defaults: defaults)
        try await move(scroll, to: 20_000)
        let area = try #require(screen.window.descendant(SelectGestureArea.Area.self))

        // 3 → 1 → 3 → 10 → 6 → 3. 칸 크기의 비로 가장 가까운 단계다.
        for (scale, columns) in [(2.6, 1), (0.35, 3), (0.3, 10), (1.8, 6), (2.0, 3)] as [(CGFloat, Int)] {
            let window = scroll.convert(scroll.bounds, to: nil)
            // 화면 가운데에 가장 가까운 칸의 왼쪽 위에서 1/3, 2/3 자리를 두 손가락 사이로 둔다.
            let middle = CGPoint(x: window.midX, y: window.midY)
            let (place, frame) = try #require(shownCells(on: screen).min {
                hypot($0.value.midX - middle.x, $0.value.midY - middle.y) < hypot($1.value.midX - middle.x, $1.value.midY - middle.y)
            })
            let finger = CGPoint(x: frame.minX + frame.width / 3, y: frame.minY + frame.height * 2 / 3)
            let location = area.convert(finger, from: nil)
            // 손가락처럼 여러 번에 나눠 벌린다. 벌리는 중에 단계가 바뀌고(3 → 10이면 6을 거쳐), 바뀔 때마다 스크롤이 옮겨진 뒤 다음 움직임이 온다.
            area.handlePinch(.began, scale: 1, at: location)
            for part in 1...8 {
                area.handlePinch(.changed, scale: pow(scale, CGFloat(part) / 8), at: location)
                try await Task.sleep(for: .milliseconds(40))
            }
            area.handlePinch(.ended, scale: scale, at: location)
            // 놓은 크기에서 새 칸 크기로 줄어드는 움직임이 끝날 때까지 기다린다.
            let width = PhotoGrid.cellSize(gridWidth: scroll.bounds.width, columns: columns).width
            try await waitUntil { shownCells(on: screen)[place].map { abs($0.width - width) < 0.5 } == true }
            try await Task.sleep(for: .milliseconds(100))

            #expect(defaults.integer(forKey: GridColumns.storageKey) == columns)
            let after = try #require(shownCells(on: screen)[place], "\(columns)칸으로 바꾼 뒤 손가락 밑의 사진이 화면에 없다")
            let landed = after.minY + after.height * 2 / 3
            #expect(abs(landed - finger.y) < 2, "\(columns)칸: 사진의 같은 자리가 \(finger.y)에서 \(landed)로 옮겨 갔다")
        }
    }

    @Test("한 번에 크게 벌려 여러 단계를 빠르게 지날 때, 손가락 밑에 있던 사진이 그 자리에 남아야 한다", .timeLimit(.minutes(1)))
    func fastPinchAcrossStepsKeepsPhoto() async throws {
        let suite = "PhotoGridScrollTests.fast.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(10, forKey: GridColumns.storageKey)
        let (screen, scroll, _, _) = try await folder(days: Self.mixedDays + Array(repeating: 7, count: 200), defaults: defaults)
        try await move(scroll, to: 3_000)
        let area = try #require(screen.window.descendant(SelectGestureArea.Area.self))
        let window = scroll.convert(scroll.bounds, to: nil)
        let middle = CGPoint(x: window.midX, y: window.midY)
        let (place, frame) = try #require(shownCells(on: screen).min {
            hypot($0.value.midX - middle.x, $0.value.midY - middle.y) < hypot($1.value.midX - middle.x, $1.value.midY - middle.y)
        })
        let finger = CGPoint(x: frame.midX, y: frame.midY)
        let location = area.convert(finger, from: nil)
        // 화면 시험의 손가락처럼 1초 안에 60번 남짓 움직여 10 → 6 → 3 → 1을 지난다.
        area.handlePinch(.began, scale: 1, at: location)
        for part in 1...60 {
            area.handlePinch(.changed, scale: pow(6, CGFloat(part) / 60), at: location)
            try await Task.sleep(for: .milliseconds(8))
        }
        area.handlePinch(.ended, scale: 6, at: location)
        let width = PhotoGrid.cellSize(gridWidth: scroll.bounds.width, columns: 1).width
        try await waitUntil { shownCells(on: screen)[place].map { abs($0.width - width) < 0.5 } == true }
        try await Task.sleep(for: .milliseconds(400))
        #expect(defaults.integer(forKey: GridColumns.storageKey) == 1)
        let after = try #require(shownCells(on: screen)[place], "손가락 밑의 사진이 화면에 없다")
        #expect(abs(after.midY - finger.y) < after.height / 2 + 2, "사진이 \(finger.y)에서 \(after.midY)로 옮겨 갔다")
    }

    @Test("고르는 중에 칸 크기를 바꿀 때, 고른 사진이 그대로고 휴지통을 비우는 중처럼 막힌 그리드는 벌리기를 받지 않아야 한다",
          .timeLimit(.minutes(1)))
    func pinchKeepsSelection() async throws {
        let suite = "PhotoGridScrollTests.selecting.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cells = library.photos.prefix(12).map { PhotoGridCell(photo: $0) }
        let box = SelectionBox()
        box.selection = .selecting(cells[4], in: .selecting(cells[1], in: nil))
        let before = box.selection
        let isDisabled = DisabledBox()
        let screen = try HostedScreen(
            SelectingGrid(cells: CellsBox(cells), repository: MockPhotoRepository(library: library), box: box, isDisabled: isDisabled)
                .defaultAppStorage(defaults)
        )
        try await waitUntil { screen.window.descendant(SelectGestureArea.Area.self)?.pinch.view != nil }
        let area = try #require(screen.window.descendant(SelectGestureArea.Area.self))
        #expect(area.pinch.isOn)

        let location = CGPoint(x: area.bounds.midX, y: 60)
        area.handlePinch(.began, scale: 1, at: location)
        area.handlePinch(.changed, scale: 0.5, at: location)
        area.handlePinch(.ended, scale: 0.5, at: location)
        try await Task.sleep(for: .milliseconds(500))
        #expect(defaults.integer(forKey: GridColumns.storageKey) == 6)
        #expect(box.selection == before)

        isDisabled.value = true
        try await waitUntil { !area.pinch.isOn }
        #expect(!area.press.isOn && !area.pan.isOn)
    }

    @Test("다른 화면에서 칸 크기 단계가 바뀌었을 때, 보던 맨 위 사진이 그 자리에 남아야 한다", .timeLimit(.minutes(1)))
    func columnsChangedElsewhereKeepsTop() async throws {
        let suite = "PhotoGridScrollTests.elsewhere.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (screen, scroll, _, _) = try await folder(days: Self.mixedDays + Array(repeating: 7, count: 200), defaults: defaults)
        // 열 칸으로 줄여도 그 사진이 목록 끝에 막히지 않을 깊이.
        try await move(scroll, to: 3_000)

        for columns in [10, 1, 3] {
            // 상태 막대 아래, 보이는 곳의 위 끝에 걸친 줄의 왼쪽 칸. 그리드가 기준으로 삼는 칸이다.
            let visibleTop = scroll.convert(scroll.bounds, to: nil).minY + scroll.adjustedContentInset.top
            let (place, frame) = try #require(shownCells(on: screen).filter { $0.value.maxY > visibleTop }.min {
                ($0.value.minY, $0.value.minX) < ($1.value.minY, $1.value.minX)
            })
            defaults.set(columns, forKey: GridColumns.storageKey)
            let width = PhotoGrid.cellSize(gridWidth: scroll.bounds.width, columns: columns).width
            try await waitUntil { shownCells(on: screen)[place].map { abs($0.width - width) < 0.5 } == true }
            // 스크롤은 새 배치가 들어간 뒤(늦으면 0.3초 뒤)에 옮긴다.
            try await Task.sleep(for: .milliseconds(500))
            let after = try #require(shownCells(on: screen)[place], "\(columns)칸으로 바뀐 뒤 보던 사진이 화면에 없다")
            #expect(abs(after.minY - frame.minY) < 2, "\(columns)칸: 보던 사진이 \(frame.minY)에서 \(after.minY)로 옮겨 갔다")
        }
    }

    @Test("큰 썸네일을 쓰는 칸을 화면 밖에 미리 그려 두었을 때, 보이는 칸만 큰 파일을 받아야 한다", .timeLimit(.minutes(1)))
    func largeThumbnailsOnlyOnScreen() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: library))
        let ids = library.photos.prefix(30).map(\.id)
        let screen = try HostedScreen(
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(ids, id: \.self) { ThumbnailView(photoId: $0, editJson: nil, repository: repository, size: .large).frame(height: 300) }
                }
            }
        )
        try await waitUntil { screen.window.descendant(UIScrollView.self) != nil }
        let scroll = try #require(screen.window.descendant(UIScrollView.self))
        // 칸이 머무는 0.35초를 넉넉히 기다린다.
        try await Task.sleep(for: .seconds(1))
        let visible = Int((scroll.bounds.height / 302).rounded(.up)) + 1
        let first = await repository.largeThumbnailReads.count
        #expect(first > 0, "보이는 칸이 큰 파일을 받지 않았다")
        #expect(first <= visible, "보이는 \(visible)칸보다 많은 \(first)칸이 큰 파일을 받았다")

        try await move(scroll, to: 302 * 20)
        try await Task.sleep(for: .seconds(1))
        let second = await repository.largeThumbnailReads.count
        #expect(second > first, "내려서 보이게 된 칸이 큰 파일을 받지 않았다")
        #expect(second <= first + visible * 2)
    }

    @Test("벌리는 동안 손가락 밑의 사진이 목록에서 빠졌을 때, 놓은 뒤 새 칸 크기로 돌아오고 칸을 누를 수 있어야 한다",
          .timeLimit(.minutes(1)))
    func pinchAfterAnchorRemoved() async throws {
        let suite = "PhotoGridScrollTests.removed.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cells = CellsBox(library.photos.prefix(12).map { PhotoGridCell(photo: $0) })
        let box = SelectionBox()
        box.selection = .selecting(cells.value[1], in: nil)
        let screen = try HostedScreen(
            SelectingGrid(cells: cells, repository: MockPhotoRepository(library: library), box: box, isDisabled: DisabledBox())
                .defaultAppStorage(defaults)
        )
        try await waitUntil { screen.window.descendant(SelectGestureArea.Area.self)?.pinch.view != nil }
        let area = try #require(screen.window.descendant(SelectGestureArea.Area.self))

        // 첫 칸 위에서 벌리기 시작한 뒤, 다시 읽은 목록에서 그 사진이 빠진다.
        let location = CGPoint(x: 20, y: 60)
        area.handlePinch(.began, scale: 1, at: location)
        area.handlePinch(.changed, scale: 0.5, at: location)
        cells.value.removeFirst()
        try await Task.sleep(for: .milliseconds(100))
        area.handlePinch(.ended, scale: 0.5, at: location)
        try await Task.sleep(for: .milliseconds(800))
        #expect(defaults.integer(forKey: GridColumns.storageKey) == 6)

        // 칸은 크기를 바꾸는 접근성 동작을 가진 요소다. 고르지 않은 칸을 누른다.
        let element = try #require(screen.elements.last {
            $0.accessibilityCustomActions?.contains { $0.name == "사진 크게 보기" } == true && !$0.isSelected
        })
        let width = PhotoGrid.cellSize(gridWidth: area.bounds.width, columns: 6).width
        let shownWidth = element.accessibilityFrame.width
        #expect(abs(shownWidth - width) < 0.5, "놓은 배율이 남아 칸이 \(shownWidth)pt다")
        let before = box.selection
        #expect(element.activate())
        try await waitUntil { box.selection != before }
    }

}

/// 그리드 폭 390pt에서 칸은 높이 122pt, 한 줄은 간격까지 124pt다. 머리글은 24pt, 장소가 있으면 40pt로 둔다.
struct SectionTopsTests {
    private let photo: Photo
    private let sections: [PhotoGridSection]
    private let tops: SectionTops

    init() throws {
        photo = try #require(try MockLibrary.load().photos.first)
        sections = [
            .init(id: "a", header: .init(day: "a", places: ""), cells: Array(repeating: .init(photo: photo), count: 3)),
            .init(id: "b", header: .init(day: "b", places: "애월"), cells: Array(repeating: .init(photo: photo), count: 7)),
            .init(id: "c", header: nil, cells: Array(repeating: .init(photo: photo), count: 2)),
        ]
        tops = SectionTops(sections: sections, gridWidth: 390, columns: 3, headerHeights: .init(day: 24, dayAndPlaces: 40))
    }

    @Test("날짜의 위 끝을 셀 때, 머리글과 줄과 날짜 사이 간격을 그린 높이대로 더해야 한다")
    func addsDrawnHeights() {
        // a: 24 + 2 + 122 = 148, b: 40 + 2 + 124 * 3 - 2 = 412, c: 122. 날짜 사이는 2.
        #expect(close([tops.top(of: 0), tops.top(of: 1), tops.top(of: 2)], [0, 150, 564]))
        #expect(close([tops.top(of: "c") ?? -1], [564]))
        // 첫 날짜만 그리면 아래로 b와 c, 그 사이 간격이 남는다.
        #expect(close([tops.height(below: 0..<1), tops.height(below: 0..<0)], [2 + 412 + 2 + 122, 686]))
    }

    /// 칸 높이를 비율로 구해 소수 끝자리가 어긋날 수 있다.
    private func close(_ values: [CGFloat], _ expected: [CGFloat]) -> Bool {
        values.count == expected.count && zip(values, expected).allSatisfy { abs($0 - $1) < 0.01 }
    }

    @Test("그릴 범위를 정할 때, 범위에 걸친 날짜만 고르고 날짜 사이 간격에만 걸치면 고르지 않아야 한다")
    func picksOverlappingSections() {
        #expect(tops.indices(overlapping: 0...200) == 0..<2)
        #expect(tops.indices(overlapping: 148.5...149.5).isEmpty)
        #expect(tops.indices(overlapping: 600...2_000) == 2..<3)
    }

    @Test("긴 날짜의 일부만 범위에 걸칠 때, 걸친 줄의 칸만 만들어야 한다")
    func picksOverlappingRows() {
        // b의 첫 줄은 150 + 40 + 2 = 192에서 시작한다.
        #expect(tops.cells(of: sections[1], overlapping: 300...400) == 0..<6)
        #expect(tops.cells(of: sections[1], overlapping: 500...2_000) == 6..<7)
        #expect(tops.cells(of: sections[1], overlapping: 0...100).isEmpty)
    }
}

private extension HostedScreen {
    /// 장소 이름이 `place`인 칸.
    func find(cell place: String) async throws -> NSObject {
        for _ in 0..<200 {
            if let cell = elements.first(where: { $0.accessibilityLabel?.contains(place) == true }) { return cell }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("\(place) 칸이 없다")
        throw CancellationError()
    }
}

private extension UIGestureRecognizer {
    /// 시험의 `NSObject.isEnabled`(접근성 요소)와 이름이 겹친다.
    var isOn: Bool { value(forKey: "enabled") as? Bool ?? false }
}

@MainActor
private final class SelectionBox {
    var selection: PhotoSelection?
}

@MainActor @Observable
private final class DisabledBox {
    var value = false
}

/// 고르는 중인 그리드 하나. 고른 사진은 시험이 들고 있는 곳에 둔다.
@MainActor @Observable
private final class CellsBox {
    var value: [PhotoGridCell]
    init(_ value: [PhotoGridCell]) { self.value = value }
}

private struct SelectingGrid: View {
    let cells: CellsBox
    let repository: any PhotoRepository
    let box: SelectionBox
    let isDisabled: DisabledBox

    var body: some View {
        ScrollView {
            PhotoGrid(
                sections: [PhotoGridSection(id: "photos", header: nil, cells: cells.value)],
                repository: repository, editCount: 0,
                actions: .init(open: { _ in }, toggleStack: { _ in }),
                selection: Binding(get: { box.selection }, set: { box.selection = $0 })
            )
        }
        .disabled(isDisabled.value)
    }
}

/// 그리드 폭 390pt, 세 칸이면 한 줄은 간격까지 124pt이고 머리글은 24pt다.
@MainActor
struct GridScrollDateTests {
    @Test("스크롤하는 동안, 떠 있는 날짜는 막대 뒤에 가린 줄이 아니라 글자 바로 아래 보이는 줄의 날짜여야 한다")
    func readsRowBelowBar() throws {
        let photos = try MockLibrary.load().photos
        let first = try #require(photos.first)
        let second = try #require(photos.first { $0.dayAndPlace != first.dayAndPlace })
        // a는 머리글 24 + 간격 2 + 한 줄 122 = 148이고, b는 150에서 시작한다.
        let sections: [PhotoGridSection] = [
            .init(id: "a", header: .init(day: "a", places: ""), cells: Array(repeating: .init(photo: first), count: 3)),
            .init(id: "b", header: .init(day: "b", places: ""), cells: Array(repeating: .init(photo: second), count: 3)),
        ]
        let tops = SectionTops(sections: sections, gridWidth: 390, columns: 3, headerHeights: .init(day: 24, dayAndPlaces: 40))
        let date = GridScrollDate()
        date.lineY = 120
        // 그리드가 화면 위 끝에서 140pt 올라갔다. 화면 위 끝(막대 뒤)은 a의 줄이지만 글자 높이(120)는 b의 줄이다.
        date.follow(gridTop: -140, in: sections, tops: tops)
        #expect(date.text == second.dayAndPlace)
        // 그리드 위 끝이 아직 글자 높이에 닿지 않았으면 띄우지 않는다.
        date.follow(gridTop: 130, in: sections, tops: tops)
        #expect(date.text == nil)
    }
}

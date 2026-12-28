import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

/// 두 손가락으로 칸 크기를 바꾸는 규칙. 손가락이 하는 일은 `PhotoGridScrollTests`와 UI 테스트에서 본다.
struct GridColumnsTests {
    @Test("저장된 칸 수가 단계가 아닐 때, 가장 가까운 단계로 읽어야 한다")
    func nearestStep() {
        #expect([0, 1, 2, 3, 4, 5, 6, 8, 9, 10, 40].map(GridColumns.nearest) == [1, 1, 1, 3, 3, 6, 6, 6, 10, 10, 10])
    }

    @Test("손가락을 벌리거나 오므린 채 놓을 때, 칸 크기의 비가 가장 가까운 단계로 가야 한다")
    func settlesToNearestStep() {
        #expect(GridColumns.settled(from: 3, scale: 3) == 1)
        #expect(GridColumns.settled(from: 3, scale: 0.3) == 10)
        #expect(GridColumns.settled(from: 3, scale: 0.5) == 6)
        #expect(GridColumns.settled(from: 10, scale: 3.4) == 3)
        #expect(GridColumns.settled(from: 1, scale: 0.1) == 10)
        // 끝 단계에서 더 가면 그대로다.
        #expect(GridColumns.settled(from: 1, scale: 4) == 1)
        #expect(GridColumns.settled(from: 10, scale: 0.2) == 10)
    }

    @Test("조금만 벌리거나 오므린 채 놓을 때, 그쪽으로 한 단계 가고 거의 움직이지 않았으면 그대로여야 한다")
    func shortPinchMovesOneStep() {
        #expect(GridColumns.settled(from: 3, scale: 1.2) == 1)
        #expect(GridColumns.settled(from: 3, scale: 0.85) == 6)
        #expect(GridColumns.settled(from: 6, scale: 0.85) == 10)
        #expect(GridColumns.settled(from: 3, scale: 1.05) == 3)
        #expect(GridColumns.settled(from: 3, scale: 0.95) == 3)
        #expect(GridColumns.settled(from: 3, scale: .nan) == 3)
    }

    @Test("어느 단계에서든 손가락 사이를 10% 벌리거나 오므리면, 그쪽으로 한 단계 가야 한다", arguments: GridColumns.steps)
    func oneStepEverywhere(columns: Int) {
        let out = GridColumns.settled(from: columns, scale: 1.11)
        let into = GridColumns.settled(from: columns, scale: 1 / 1.11)
        #expect(out == GridColumns.larger(than: columns) ?? columns)
        #expect(into == GridColumns.smaller(than: columns) ?? columns)
        // 떨림이나 두 손가락 스크롤 정도로는 그대로다.
        #expect(GridColumns.settled(from: columns, scale: 1.08) == columns)
        #expect(GridColumns.settled(from: columns, scale: 1 / 1.08) == columns)
    }

    @Test("천천히 놓으면 두 단계를 넘는 데 칸 크기의 비가 가장 가까운 단계만큼 벌려야 한다")
    func twoStepsNeedCellRatio() {
        // 10 → 3은 칸이 3.3배가 되는 단계라, 두 단계 사이의 가운데(√(10/3·10/6)≈2.36배)를 넘겨야 간다.
        #expect(GridColumns.settled(from: 10, scale: 2.3) == 6)
        #expect(GridColumns.settled(from: 10, scale: 2.4) == 3)
        #expect(GridColumns.settled(from: 3, scale: 0.4) == 6)
        #expect(GridColumns.settled(from: 3, scale: 0.38) == 10)
    }

    @Test("두 손가락을 함께 움직이다 사이가 조금 변했을 때, 단계가 그대로여야 한다", arguments: [CGFloat(1.05), 1.08, 1 / 1.05, 1 / 1.08] as [CGFloat])
    func fingersMovingTogetherKeepStep(scale: CGFloat) {
        #expect(GridColumns.live(from: 3, current: 3, scale: scale) == 3)
    }

    /// 시작한 단계에서 손가락 배율을 차례로 밟아 가며 보이는 단계.
    private func liveSteps(from start: Int, through scales: [CGFloat]) -> [Int] {
        var current = start
        return scales.map { scale in
            current = GridColumns.live(from: start, current: current, scale: scale)
            return current
        }
    }

    @Test("벌리는 중에 10%를 넘으면, 손을 떼기 전에 그쪽으로 한 단계 가야 한다", arguments: GridColumns.steps)
    func liveFirstStep(columns: Int) {
        #expect(GridColumns.live(from: columns, current: columns, scale: 1.11) == GridColumns.larger(than: columns) ?? columns)
        #expect(GridColumns.live(from: columns, current: columns, scale: 1 / 1.11) == GridColumns.smaller(than: columns) ?? columns)
        // 떨림이나 두 손가락 스크롤 정도로는 그대로다.
        #expect(GridColumns.live(from: columns, current: columns, scale: 1.08) == columns)
        #expect(GridColumns.live(from: columns, current: columns, scale: 1 / 1.08) == columns)
    }

    @Test("한 번에 이어서 벌리거나 오므릴 때, 칸 크기의 비를 따라 여러 단계를 가고 30%쯤 오므리면 한 단계에서 멈춰야 한다")
    func liveContinuesAcrossSteps() {
        let pinchIn = stride(from: 1.0, through: 0.3, by: -0.02).map { CGFloat($0) }
        #expect(liveSteps(from: 3, through: pinchIn).last == 10)
        #expect(liveSteps(from: 3, through: [0.95, 0.9, 0.85, 0.8, 0.75, 0.7]).last == 6)
        #expect(liveSteps(from: 3, through: [0.9, 0.8, 0.7, 0.6, 0.5, 0.4, 0.38]) == [6, 6, 6, 6, 6, 6, 10])
        // 10 → 1은 칸이 10배가 되는 단계라, 3과 1 사이의 가운데(10/√3≈5.8배)를 넘겨야 간다.
        let spread = stride(from: 1.0, through: 6.0, by: 0.05).map { CGFloat($0) }
        #expect(liveSteps(from: 10, through: spread).last == 1)
        #expect(liveSteps(from: 10, through: [1.05, 1.11, 1.2, 1.5, 1.8]) == [10, 6, 6, 6, 6])
    }

    @Test("벌리다 되돌아올 때, 시작한 단계로 돌아가되 경계에서 떨려도 단계가 오가지 않아야 한다")
    func liveReturnsWithHysteresis() {
        // 3에서 오므려 6이 된 뒤 경계(1/1.1≈0.909) 근처에서 떨려도 6이다. 5% 넘게 되돌아오면 3이다.
        #expect(liveSteps(from: 3, through: [0.9, 0.92, 0.89, 0.93, 0.9]) == [6, 6, 6, 6, 6])
        #expect(liveSteps(from: 3, through: [0.9, 0.97]) == [6, 3])
        // 반대로 벌리면 시작한 단계를 지나 1까지 간다.
        #expect(liveSteps(from: 3, through: [0.9, 1.0, 1.2]) == [6, 3, 1])
        // 6 → 10의 경계(3/√60≈0.387)에서도 같다.
        #expect(liveSteps(from: 3, through: [0.9, 0.38, 0.39, 0.395, 0.38]) == [6, 10, 10, 10, 10])
    }

    @Test("손가락을 따라 그림을 키울 때, 끝 단계를 조금만 넘어야 한다")
    func clampsShownScale() {
        #expect(abs(GridColumns.shownScale(10, from: 3) - 3.45) < 0.001)
        #expect(abs(GridColumns.shownScale(0.01, from: 3) - 0.255) < 0.001)
        #expect(GridColumns.shownScale(1.4, from: 3) == 1.4)
    }

    @Test("손짓 없이 한 단계씩 바꿀 때, 끝 단계 다음은 없어야 한다")
    func neighbors() {
        #expect(GridColumns.steps.map(GridColumns.larger) == [nil, 1, 3, 6])
        #expect(GridColumns.steps.map(GridColumns.smaller) == [3, 6, 10, nil])
    }

    @Test("칸 크기에 맞는 썸네일을 고를 때, 한 줄에 한 장만 큰 썸네일이어야 한다", arguments: [CGFloat(375), 390, 430])
    func thumbnailSize(width: CGFloat) {
        let sizes = GridColumns.steps.map {
            ThumbnailSize.fitting(cell: PhotoGrid.cellSize(gridWidth: width, columns: $0), displayScale: 3)
        }
        #expect(sizes == [.large, .small, .small, .small])
    }
}

/// 손가락 밑의 사진을 단계를 바꾼 뒤 같은 자리에 두는 계산. 폭 390pt, 머리글 24pt(장소가 있으면 40pt)로 둔다.
struct GridZoomAnchorTests {
    private let sections: [PhotoGridSection]
    private let headers = HeaderHeights(day: 24, dayAndPlaces: 40)

    init() throws {
        let photos = try MockLibrary.load().photos
        try #require(photos.count >= 14)
        let cells = photos.prefix(14).map { PhotoGridCell(photo: $0) }
        sections = [
            .init(id: "a", header: .init(day: "a", places: ""), cells: Array(cells[0..<4])),
            .init(id: "b", header: .init(day: "b", places: "애월"), cells: Array(cells[4..<14])),
        ]
    }

    private func tops(_ sections: [PhotoGridSection], _ columns: Int) -> SectionTops {
        SectionTops(sections: sections, gridWidth: 390, columns: columns, headerHeights: headers)
    }

    @Test("세 칸에서 한 칸으로 바꿀 때, 손가락 밑의 사진의 같은 자리를 돌려줘야 한다")
    func keepsCellAndUnit() throws {
        let three = tops(sections, 3)
        // b의 다섯째 칸(둘째 줄 가운데)의 왼쪽 위에서 1/4, 3/4 자리.
        let cell = three.frame(ofCell: 4, inSection: 1)
        let anchor = try #require(GridZoomAnchor(
            at: CGPoint(x: cell.minX + cell.width / 4, y: cell.minY + cell.height * 3 / 4), in: sections, tops: three
        ))
        #expect(anchor.cellId == sections[1].cells[4].id)
        #expect(abs(anchor.unit.x - 0.25) < 0.001 && abs(anchor.unit.y - 0.75) < 0.001)

        let one = tops(sections, 1)
        let point = try #require(anchor.point(in: sections, tops: one))
        let frame = one.frame(ofCell: 4, inSection: 1)
        #expect(abs(point.x - (frame.minX + frame.width / 4)) < 0.001)
        #expect(abs(point.y - (frame.minY + frame.height * 3 / 4)) < 0.001)
    }

    @Test("머리글 없이 이은 작은 단계로 바꿀 때, 같은 사진을 이은 순서의 자리에서 찾아야 한다")
    func findsCellInJoinedSections() throws {
        let three = tops(sections, 3)
        let cell = three.frame(ofCell: 0, inSection: 1)
        let anchor = try #require(GridZoomAnchor(at: CGPoint(x: cell.midX, y: cell.midY), in: sections, tops: three))
        let joined = sections.joined
        #expect(joined.count == 1 && joined[0].header == nil && joined[0].cells.count == 14)

        let ten = tops(joined, 10)
        let point = try #require(anchor.point(in: joined, tops: ten))
        // b의 첫 칸은 이은 순서로 다섯째 칸이라 첫 줄 다섯째 자리다.
        #expect(ten.frame(ofCell: 4, inSection: 0).contains(point))
    }

    @Test("머리글, 줄 끝의 빈자리, 그리드 위아래에서 벌릴 때, 가장 가까운 칸을 기준으로 삼아야 한다")
    func nearestCellOutsideCells() throws {
        let three = tops(sections, 3)
        // b의 머리글은 a의 두 줄(124 * 2 - 2) 아래 간격 2pt 뒤에서 시작한다.
        let header = try #require(GridZoomAnchor(at: CGPoint(x: 10, y: three.top(of: 1) + 5), in: sections, tops: three))
        #expect(header.cellId == sections[1].cells[0].id)
        #expect(header.unit.y < 0)
        // a의 둘째 줄은 한 칸뿐이라 오른쪽이 비어 있다.
        let row = three.frame(ofCell: 3, inSection: 0)
        let blank = try #require(GridZoomAnchor(at: CGPoint(x: 380, y: row.midY), in: sections, tops: three))
        #expect(blank.cellId == sections[0].cells[3].id)
        // 그리드 바깥의 점도 가장 가까운 칸으로 찾는다. 사진이 적은 폴더의 아래 빈자리에서 벌릴 수 있다.
        let above = try #require(GridZoomAnchor(at: CGPoint(x: 10, y: -80), in: sections, tops: three))
        #expect(above.cellId == sections[0].cells[0].id)
        let last = try #require(sections.last?.cells.indices.last)
        let lastFrame = three.frame(ofCell: last, inSection: sections.count - 1)
        let below = try #require(GridZoomAnchor(at: CGPoint(x: lastFrame.midX, y: three.height + 300), in: sections, tops: three))
        #expect(below.cellId == sections[sections.count - 1].cells[last].id)
        #expect(below.unit.y > 1)
    }

    @Test("그리드에서 사진이 빠졌을 때, 바꾼 뒤의 자리는 없어야 한다")
    func missingCell() throws {
        let three = tops(sections, 3)
        let anchor = try #require(GridZoomAnchor(at: CGPoint(x: 10, y: 30), in: sections, tops: three))
        let rest = [PhotoGridSection(id: "b", header: nil, cells: sections[1].cells)]
        #expect(anchor.point(in: rest, tops: tops(rest, 1)) == nil)
    }
}

/// 손짓끼리 겹치지 않게 하는 규칙.
struct GridTapPauseTests {
    @Test("벌리는 중에 먼저 풀렸어도 실제로 손을 뗀 때부터 잠시 칸 누르기를 막아야 한다")
    func pausesFromActualLift() {
        let start = ContinuousClock.now
        var pause = GridTapPause()
        #expect(!pause.suppresses(isPinching: false, at: start))
        #expect(pause.suppresses(isPinching: true, at: start))
        // 손가락 밑 사진이 빠져 벌리는 중에 풀렸다.
        pause.lift(at: start)
        // 0.5초 뒤 실제로 손을 뗐다. 그 뒤 늦게 떨어진 손가락의 탭은 막는다.
        let lifted = start + .milliseconds(500)
        pause.lift(at: lifted)
        #expect(pause.suppresses(isPinching: false, at: lifted + .milliseconds(300)))
        #expect(!pause.suppresses(isPinching: false, at: lifted + .milliseconds(450)))
    }
}

struct GridGestureTests {
    typealias Area = SelectGestureArea.Area

    @Test("끌어 고르는 손가락이 보이는 영역의 끝에 갔을 때, 그쪽으로 끝에 가까울수록 빠르게 스크롤하고 가운데서는 멈춰야 한다")
    func autoScrollSpeedNearEdges() {
        let visible: ClosedRange<CGFloat> = 100...800
        let edge = Area.autoScrollEdge
        let fastest = Area.autoScrollMaxSpeed
        #expect(Area.autoScrollSpeed(at: 450, in: visible) == 0)
        #expect(Area.autoScrollSpeed(at: 100 + edge + 1, in: visible) == 0)
        #expect(Area.autoScrollSpeed(at: 100 + edge / 2, in: visible) == -fastest / 2)
        #expect(Area.autoScrollSpeed(at: 800 - edge / 2, in: visible) == fastest / 2)
        // 끝 밖(내비게이션 막대나 선택 막대 위)이면 가장 빠르다.
        #expect(Area.autoScrollSpeed(at: 40, in: visible) == -fastest)
        #expect(Area.autoScrollSpeed(at: 900, in: visible) == fastest)
        // 아주 낮은 영역에서는 위아래 끝이 겹치지 않게 높이의 3분의 1까지만 쓴다.
        #expect(Area.autoScrollSpeed(at: 150, in: 100...250) == 0)
    }

    /// 스크롤 뷰 안의 좌표다. 스크롤하면 보이는 범위가 옮겨 가고 시작한 곳은 그대로라 화면 밖으로 나간다.
    @Test("저절로 스크롤해 시작한 곳이 화면 밖으로 나갔을 때, 손을 떼지 않고 반대쪽 끝으로 가면 되돌아 스크롤해야 한다")
    func autoScrollTurnsBack() {
        let fastest = Area.autoScrollMaxSpeed
        let top: ClosedRange<CGFloat> = 1_000...1_700
        let below: ClosedRange<CGFloat> = 5_000...5_700

        // 아래로: 끌어 내려가 스크롤한 뒤 위 끝에서 되돌아온다.
        #expect(Area.autoScrollSpeed(at: 1_710, from: 1_200, in: top, hasScrolled: false) == fastest)
        #expect(Area.autoScrollSpeed(at: 4_990, from: 1_200, in: below, hasScrolled: true) == -fastest)
        // 위로: 끌어 올라가 스크롤한 뒤 아래 끝에서 되돌아온다.
        #expect(Area.autoScrollSpeed(at: 4_990, from: 5_500, in: below, hasScrolled: false) == -fastest)
        #expect(Area.autoScrollSpeed(at: 1_710, from: 5_500, in: top, hasScrolled: true) == fastest)
        // 스크롤하기 전에는 그 끝 쪽으로 30pt 넘게 끈 때만이다. 아래 끝 줄을 옆으로 끄는 동안 흐르지 않는다.
        #expect(Area.autoScrollSpeed(at: 1_690, from: 1_680, in: top, hasScrolled: false) == 0)
        #expect(Area.autoScrollSpeed(at: 1_010, from: 1_200, in: top, hasScrolled: false) < 0)
        #expect(Area.autoScrollSpeed(at: 1_350, from: 1_200, in: top, hasScrolled: true) == 0)
    }

    @Test("벌리는 중일 때, 꾹 누르기와 끌어 고르기가 시작되지 않아야 한다")
    func pinchBlocksSelecting() {
        #expect(!Area.mayBegin(.press, while: [.pinch]))
        #expect(!Area.mayBegin(.pan, while: [.pinch]))
        #expect(Area.mayBegin(.press, while: []))
        #expect(Area.mayBegin(.pan, while: []))
    }

    @Test("꾹 누르거나 끌어 고르는 중일 때, 벌리기가 시작되지 않아야 한다")
    func selectingBlocksPinch() {
        #expect(!Area.mayBegin(.pinch, while: [.press]))
        #expect(!Area.mayBegin(.pinch, while: [.pan]))
        #expect(Area.mayBegin(.pinch, while: []))
    }

    @Test("놓은 뒤 새 칸 크기로 돌아가는 중일 때, 꾹 누르기와 끌어 고르기가 시작되지 않고 다시 벌릴 수는 있어야 한다")
    func settlingBlocksSelecting() {
        #expect(!Area.mayBegin(.press, while: [], settling: true))
        #expect(!Area.mayBegin(.pan, while: [], settling: true))
        #expect(Area.mayBegin(.pinch, while: [], settling: true))
    }

    @Test("벌리기를 시작할 때, 두 손가락의 가운데가 그리드와 그 아래 빈자리면 받고 그리드 위의 버튼 줄이면 받지 않아야 한다")
    func pinchStartsOnGridOrBelow() {
        let grid = CGRect(x: 0, y: 0, width: 390, height: 124)
        #expect(Area.pinchMayStart(at: CGPoint(x: 200, y: 60), in: grid))
        #expect(Area.pinchMayStart(at: CGPoint(x: 200, y: 500), in: grid))
        #expect(!Area.pinchMayStart(at: CGPoint(x: 200, y: -10), in: grid))
    }

    @MainActor @Test("두 손가락을 댈 때, 벌리기가 꾹 누르기의 실패를 기다리지 않아야 한다")
    func pinchDoesNotWaitForPress() {
        let area = Area()
        #expect(!area.gestureRecognizer(area.press, shouldBeRequiredToFailBy: area.pinch))
    }
}

/// 벌리기 인식기가 손가락을 세는 규칙. 손가락이 하나씩 닿는 실제 손짓은 `GridPinchUITests`가 본다.
struct PinchFingersTests {
    @Test("한 손가락으로 스크롤하다 둘째 손가락이 닿을 때, 닿은 때의 사이를 1로 재고 움직이면 시작해야 한다")
    func secondFingerStartsPinch() {
        var fingers = PinchFingers<Int>()
        fingers.down(1, at: CGPoint(x: 100, y: 400))
        fingers.move(1, to: CGPoint(x: 100, y: 370))
        let early = fingers.start()
        #expect(!early)
        fingers.down(2, at: CGPoint(x: 200, y: 370))
        #expect(fingers.scale == 1)
        fingers.move(2, to: CGPoint(x: 210, y: 370))
        let started = fingers.start()
        #expect(started)
        #expect(fingers.isPinching)
        #expect(abs(fingers.scale - 1.1) < 0.000_1)
        let restarted = fingers.start()
        #expect(!restarted)
    }

    @Test("손가락 하나를 뗄 때, 벌리기가 끝나고 뗀 때의 배율이 남고 다시 시작하지 않아야 한다")
    func liftingOneFingerEnds() {
        var fingers = PinchFingers<Int>()
        fingers.down(1, at: .zero)
        fingers.down(2, at: CGPoint(x: 100, y: 0))
        fingers.move(2, to: CGPoint(x: 130, y: 0))
        let started = fingers.start()
        #expect(started)
        fingers.up(2)
        #expect(!fingers.isPinching)
        #expect(abs(fingers.scale - 1.3) < 0.000_1)
        // 남은 손가락이 움직여도, 다른 손가락을 다시 대도 다시 시작하지 않는다.
        fingers.move(1, to: CGPoint(x: 0, y: -60))
        fingers.down(3, at: CGPoint(x: 50, y: 0))
        fingers.move(3, to: CGPoint(x: 80, y: 0))
        let restarted = fingers.start()
        #expect(!restarted)
        #expect(abs(fingers.scale - 1.3) < 0.000_1)
    }

    @Test("둘째 손가락이 움직이기 전에 떨어질 때, 벌리기로 치지 않고 다음 손가락이 닿은 때부터 다시 재야 한다")
    func tapBeforeMovingDoesNotCount() {
        var fingers = PinchFingers<Int>()
        fingers.down(1, at: .zero)
        fingers.down(2, at: CGPoint(x: 100, y: 0))
        fingers.up(2)
        #expect(fingers.startDistance == nil)
        fingers.down(3, at: CGPoint(x: 50, y: 0))
        fingers.move(3, to: CGPoint(x: 100, y: 0))
        let started = fingers.start()
        #expect(started)
        #expect(abs(fingers.scale - 2) < 0.000_1)
    }

    @Test("셋째 손가락이 닿을 때, 받지 않고 두 손가락으로만 재야 한다")
    func ignoresThirdFinger() {
        var fingers = PinchFingers<Int>()
        fingers.down(1, at: .zero)
        fingers.down(2, at: CGPoint(x: 100, y: 0))
        let accepted = fingers.down(3, at: CGPoint(x: 300, y: 0))
        #expect(!accepted)
        fingers.move(3, to: CGPoint(x: 900, y: 0))
        #expect(fingers.scale == 1)
    }

    @Test("두 손가락이 한 점에 닿았을 때, 배율이 1에 머물러야 한다")
    func overlappingFingersKeepScale() {
        var fingers = PinchFingers<Int>()
        fingers.down(1, at: .zero)
        fingers.down(2, at: .zero)
        fingers.move(2, to: CGPoint(x: 50, y: 0))
        #expect(fingers.scale == 1)
    }
}

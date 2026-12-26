import SwiftUI

/// 사진 그리드 한 줄의 칸 수. 사진 앱처럼 두 손가락으로 벌리고 오므려 단계 사이를 오간다.
enum GridColumns {
    /// 1은 사진을 자르지 않고 칸 안에 맞춘다. 6과 10은 칸이 작아 표시를 줄이고 날짜 머리글 없이 이어 놓는다.
    static let steps = [1, 3, 6, 10]
    /// 앱을 다시 열어도, 다른 화면으로 가도 같은 단계를 쓴다.
    static let storageKey = "photoGrid.columns"
    /// 단계가 생기기 전 그리드의 칸 수.
    static let standard = 3

    /// 저장된 값이 단계가 아니면(예전 값, 잘못 쓴 값) 가장 가까운 단계로 읽는다. 같은 거리면 큰 칸이다.
    static func nearest(to count: Int) -> Int {
        steps.min { abs($0 - count) < abs($1 - count) } ?? standard
    }

    /// 칸이 작아 날짜 머리글과 LIVE, 길이 같은 표시를 빼는 단계.
    static func isCompact(_ columns: Int) -> Bool { columns >= 6 }

    /// 벌리는 중에 보일 단계. `scale`은 벌리기를 시작한 때(두 번째 손가락이 닿은 때)부터의 배율이고 `start`는 그때의 단계다.
    /// 손을 떼기 전에 바꿔서, 알아들은 것이 바로 보이고 이어서 벌리면 다음 단계로 간다(사진 앱과 같다).
    /// 고르는 규칙은 놓을 때와 같다(`settled`). 첫 단계는 10%만 벌려도 가고, 그다음은 칸 크기의 비로 가장 가까운 단계다.
    /// 그래서 30%쯤 오므리면 3에서 6으로 가고 10까지 넘어가지 않는다.
    /// 시작한 단계 쪽으로 되돌아갈 때만 `hysteresis`(5%)를 더 가야 한다. 경계에서 손가락이 떨려 단계가 오가지 않게 한다.
    static func live(from start: Int, current: Int, scale: CGFloat) -> Int {
        let next = settled(from: start, scale: scale)
        guard next != current else { return current }
        let isReturning = (next - current).signum() == (start - current).signum()
        guard isReturning else { return next }
        // 지금 단계 쪽으로 5% 당긴 배율에서도 되돌아가면 되돌아간다.
        let held = settled(from: start, scale: start < current ? scale / (1 + hysteresis) : scale * (1 + hysteresis))
        return (held - current).signum() == (next - current).signum() ? held : current
    }

    /// 손을 뗐을 때 맞출 단계. 벌리는 중에 보이던 단계(`live`)를 지키고, 튕기듯 놓았으면(`reach`) 그 빠르기만큼 더 간다.
    static func released(from start: Int, current: Int, scale: CGFloat, velocity: CGFloat) -> Int {
        let flung = settled(from: start, scale: scale, velocity: velocity)
        return flung != settled(from: start, scale: scale) ? flung : live(from: start, current: current, scale: scale)
    }

    /// 시작한 단계 쪽으로 되돌아갈 때 더 가야 하는 몫. 두 손가락을 대고 있을 때의 떨림(1, 2%)보다 크다.
    static let hysteresis: CGFloat = 0.05

    /// 손가락 사이가 `scale`배가 된 채 놓았을 때 맞출 단계. `velocity`는 놓는 순간의 빠르기(초당 배율)다.
    /// 칸 크기의 비로 가장 가까운 단계를 고르고, 한 단계 문턱(`oneStep`)만 넘었어도 그쪽으로 한 단계는 옮긴다.
    /// 빠르게 놓으면 그 빠르기로 조금 더 간 것으로 보고 고른다(`reach`).
    static func settled(from columns: Int, scale: CGFloat, velocity: CGFloat = 0) -> Int {
        guard scale.isFinite, scale > 0 else { return columns }
        let reach = reach(scale: scale, velocity: velocity)
        guard abs(reach) >= log(1 + oneStep) else { return columns }
        let target = log(CGFloat(columns)) - reach
        let nearest = steps.min { abs(log(CGFloat($0)) - target) < abs(log(CGFloat($1)) - target) } ?? columns
        if reach > 0 { return nearest < columns ? nearest : larger(than: columns) ?? columns }
        return nearest > columns ? nearest : smaller(than: columns) ?? columns
    }

    /// 손가락이 간 거리에 놓는 순간의 빠르기를 더한 로그 배율. 벌렸으면 양수, 오므렸으면 음수다.
    /// 빠르기는 튕긴 손에만 더한다. `flickStart`(6%) 넘게 움직였고 빠르기가 `flickSpeed`(초당 1배) 이상일 때다.
    /// 그래서 천천히 벌리면 문턱은 10% 그대로이고, 튕기면 6%에서도 한 단계 간다.
    /// 빠르기는 이미 움직인 방향으로만 더한다. 손을 떼며 손가락이 살짝 되돌아오는 움직임이 벌린 것을 지우지 않게 한다.
    static func reach(scale: CGFloat, velocity: CGFloat) -> CGFloat {
        let moved = log(scale)
        let speed = velocity / scale
        guard speed.isFinite, abs(moved) >= log(1 + flickStart), abs(speed) >= flickSpeed else { return moved }
        let extra = min(log(maxFlickBoost), max(-log(maxFlickBoost), speed * flickProjection))
        return extra * moved > 0 ? moved + extra : moved
    }

    /// 이만큼(10%) 벌리거나 오므리면 한 단계는 옮긴다. 두 손가락을 대고 가만히 있을 때의 떨림(1, 2%)과
    /// 두 손가락으로 스크롤할 때 사이가 변하는 정도(5% 안팎, 어림)보다 크고, 손가락 끝을 살짝 벌리는 정도다.
    static let oneStep: CGFloat = 0.10
    /// 이만큼(6%) 넘게 움직여야 빠르기를 본다. 두 손가락 스크롤에서 사이가 변하는 정도보다 크다.
    static let flickStart: CGFloat = 0.06
    /// 빠르기를 보는 가장 느린 값(초당 로그 배율). 두 손가락 스크롤에서 사이가 변하는 빠르기(0.2초에 5%, 초당 0.25배 안팎)의
    /// 네 배이고, 시뮬레이터의 빠른 오므리기(초당 2.7배)보다 느리다.
    static let flickSpeed: CGFloat = 1.0
    /// 놓은 뒤에도 이 시간(초)만큼 같은 빠르기로 갔다고 본다. iOS 스크롤이 손을 뗀 뒤 미끄러지는 것을 짧게 줄인 값이다.
    static let flickProjection: CGFloat = 0.2
    /// 빠르기로 더하는 배율의 끝. 가장 좁은 단계 간격(6↔10, 1.67배)쯤이라 빠르게 놓아도 한 단계를 더 넘지 않는다.
    static let maxFlickBoost: CGFloat = 1.7

    /// 사진이 더 크게 보이는(칸 수가 적은) 다음 단계.
    static func larger(than columns: Int) -> Int? { steps.last { $0 < columns } }

    /// 사진이 더 작게 보이는(칸 수가 많은) 다음 단계.
    static func smaller(than columns: Int) -> Int? { steps.first { $0 > columns } }

    /// 손가락을 따라 그림을 키우고 줄이는 범위. 끝 단계를 넘어서는 조금만 더 간다.
    static func shownScale(_ scale: CGFloat, from columns: Int) -> CGFloat {
        let smallest = CGFloat(columns) / CGFloat(steps.last ?? columns) * 0.85
        let largest = CGFloat(columns) / CGFloat(steps.first ?? columns) * 1.15
        return min(largest, max(smallest, scale.isFinite ? scale : 1))
    }

    /// UI 테스트가 정한 단계(`CHAENPICS_GRID_COLUMNS`)로 시작하고, 단위 테스트가 띄운 앱은 처음 단계로 시작한다.
    /// 테스트 시뮬레이터는 여러 작업이 같이 써서, 앞선 실행이 남긴 단계로 칸 자리를 세는 테스트가 깨지지 않게 한다.
    static func prepareForTests(environment: [String: String], defaults: UserDefaults = .standard) {
        if let value = environment["CHAENPICS_GRID_COLUMNS"].flatMap(Int.init) {
            defaults.set(nearest(to: value), forKey: storageKey)
        } else if environment["XCTestConfigurationFilePath"] != nil {
            defaults.removeObject(forKey: storageKey)
        }
    }

    /// 그리드가 보이는 영역 밖에 그려 두는 여유와 한 번에 늘리는 양(`BuiltRange`). 칸이 작을수록 화면 하나에 칸이 많아
    /// 여유를 줄이고 조금씩 늘린다. 한 줄에 열 장이면 한 번에 칸 25개 남짓을 만든다.
    static func buildMargin(_ columns: Int) -> BuildMargin {
        switch columns {
        case ..<6: BuildMargin(margin: 1, step: 0.5)
        case 6..<10: BuildMargin(margin: 0.5, step: 0.2)
        default: BuildMargin(margin: 0.5, step: 0.12)
        }
    }

    /// VoiceOver가 바뀐 뒤 읽는 말.
    static func spokenText(_ columns: Int) -> String { "한 줄에 \(columns)장" }
}

/// 그릴 범위의 여유. 화면 높이를 1로 센다.
struct BuildMargin: Equatable {
    let margin: CGFloat
    let step: CGFloat

    func scaled(by height: CGFloat) -> (margin: CGFloat, step: CGFloat) { (margin * height, step * height) }
}

/// 두 손가락 사이에 있던 사진과 그 안의 자리. 단계를 바꾼 뒤 이 사진의 같은 자리를 손가락 밑에 둔다.
struct GridZoomAnchor: Equatable {
    let cellId: PhotoGridCell.ID
    /// 칸 왼쪽 위에서 잰 자리를 칸 크기로 나눈 값. 머리글이나 빈자리에서 시작했으면 0과 1 밖일 수 있다.
    let unit: CGPoint

    /// `point`(그리드 왼쪽 위가 원점)에 있거나 가장 가까운 칸. 머리글이면 그 날짜의 첫 칸, 줄 끝의 빈자리면 그 줄의 마지막 칸이다.
    init?(at point: CGPoint, in sections: [PhotoGridSection], tops: SectionTops) {
        guard let place = tops.nearestCell(to: point, in: sections) else { return nil }
        let frame = tops.frame(ofCell: place.cell, inSection: place.section)
        cellId = sections[place.section].cells[place.cell].id
        unit = CGPoint(
            x: frame.width > 0 ? (point.x - frame.minX) / frame.width : 0,
            y: frame.height > 0 ? (point.y - frame.minY) / frame.height : 0
        )
    }

    /// 바뀐 배치에서 같은 사진의 같은 자리. 사진이 없으면 nil이다.
    func point(in sections: [PhotoGridSection], tops: SectionTops) -> CGPoint? {
        for (sectionIndex, section) in sections.enumerated() {
            guard let cellIndex = section.cells.firstIndex(where: { $0.id == cellId }) else { continue }
            let frame = tops.frame(ofCell: cellIndex, inSection: sectionIndex)
            return CGPoint(x: frame.minX + unit.x * frame.width, y: frame.minY + unit.y * frame.height)
        }
        return nil
    }
}

extension ThumbnailSize {
    /// 칸을 흐리지 않게 채우는 가장 작은 썸네일. 작은 썸네일은 긴 변이 512px이라 세 칸까지는 작은 것으로 충분하다.
    /// 칸에 맞춰 넣으면(1단계) 사진의 긴 변이 칸의 긴 변에 닿아 같은 기준으로 본다.
    static func fitting(cell: CGSize, displayScale: CGFloat) -> ThumbnailSize {
        max(cell.width, cell.height) * displayScale > CGFloat(small.maxEdge) ? .large : .small
    }
}

extension [PhotoGridSection] {
    /// 날짜 머리글 없이 한 덩어리로 이은 칸. 작은 단계에서 날짜마다 줄이 끊겨 빈칸이 생기지 않게 한다.
    var joined: [PhotoGridSection] {
        let cells = flatMap(\.cells)
        return cells.isEmpty ? [] : [PhotoGridSection(id: PhotoGridSection.joinedId, header: nil, cells: cells)]
    }
}

extension PhotoGridSection {
    static let joinedId = "photoGrid.joined"
}

/// 두 손가락을 뗀 뒤 잠시 칸 누르기를 받지 않는다. 손가락 하나가 늦게 떨어져 탭으로 들어오면 사진을 열거나 고르게 된다.
struct GridTapPause {
    static let duration: Duration = .milliseconds(400)
    private(set) var liftedAt: ContinuousClock.Instant?

    /// 손을 뗐다. 벌리는 중에 먼저 풀렸어도(손가락 밑 사진이 목록에서 빠졌을 때) 실제로 뗀 때부터 다시 잰다.
    mutating func lift(at now: ContinuousClock.Instant) { liftedAt = now }

    /// 벌리는 중이거나 방금 뗐으면 칸 누르기를 막는다.
    func suppresses(isPinching: Bool, at now: ContinuousClock.Instant) -> Bool {
        isPinching || liftedAt.map { now - $0 < Self.duration } == true
    }
}

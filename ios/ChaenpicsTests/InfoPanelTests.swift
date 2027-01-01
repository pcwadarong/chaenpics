import CoreGraphics
import Testing
@testable import Chaenpics

struct InfoPanelTests {
    @Test("손을 뗐을 때, 빠르게 튕겼으면 그 방향으로 가고 아니면 반을 넘었는지로 열고 닫아야 한다", arguments: [
        (progress: 0.6, velocity: 0.0, opens: true),
        (progress: 0.5, velocity: 0.0, opens: true),
        (progress: 0.4, velocity: 0.0, opens: false),
        (progress: 0.4, velocity: 299.0, opens: false),
        (progress: 0.1, velocity: 300.0, opens: true),
        (progress: 0.9, velocity: -300.0, opens: false),
        (progress: 0.6, velocity: -299.0, opens: true),
    ])
    func settles(progress: CGFloat, velocity: CGFloat, opens: Bool) {
        #expect(InfoPanel.opens(at: progress, velocity: velocity) == opens)
    }

    @Test("사진만 보이는 데서 위로 끌 때, 손가락을 따라 올라오고 끝을 넘으면 조금만 따라가야 한다")
    func followsFinger() {
        var panel = InfoPanel()
        #expect(panel.progress == 0)
        #expect(!panel.showsInfo)

        panel.drag(lift: 100, over: 400)
        #expect(panel.progress == 0.25)
        #expect(panel.showsInfo)
        #expect(!panel.isOpen)
        panel.drag(lift: 500, over: 400)
        #expect(panel.progress == 1 + 0.25 * InfoPanel.overdragRatio)
        panel.drag(lift: -100, over: 400)
        #expect(panel.progress == -0.25 * InfoPanel.overdragRatio)
        #expect(!panel.showsInfo)

        panel.drag(lift: 300, over: 400)
        panel.endDrag(velocity: 0)
        #expect(panel.isOpen)
        #expect(panel.progress == 1)
    }

    @Test("열린 데서 아래로 끌 때, 열린 자리에서부터 내려오고 반을 넘기지 않고 놓으면 다시 열려야 한다")
    func dragsFromOpen() {
        var panel = InfoPanel(isOpen: true)
        panel.drag(lift: -100, over: 400)
        #expect(panel.progress == 0.75)
        panel.endDrag(velocity: 0)
        #expect(panel.isOpen)

        // 다음 끌기는 다시 열린 자리에서 시작한다.
        panel.drag(lift: -100, over: 400)
        #expect(panel.progress == 0.75)
        panel.endDrag(velocity: -InfoPanel.flickSpeed)
        #expect(!panel.isOpen)
        #expect(panel.progress == 0)
    }

    @Test("i를 누를 때, 끄는 중이었어도 끄기를 버리고 열고 닫기만 바꿔야 한다")
    func toggles() {
        var panel = InfoPanel()
        panel.toggle()
        #expect(panel.isOpen)
        panel.drag(lift: -50, over: 400)
        panel.toggle()
        #expect(!panel.isOpen)
        #expect(panel.progress == 0)
        panel.close()
        #expect(!panel.isOpen)
        // 끌지 않은 채 손을 뗐다는 알림만 와도 바뀌지 않는다.
        panel.endDrag(velocity: 1_000)
        #expect(!panel.isOpen)
    }

    @Test("닫히는 중에 반 넘은 자리에서 잡은 끌기를 거둘 때, 다시 열지 않고 잡기 전처럼 닫혀야 한다")
    func cancelsDragWhileClosing() {
        var panel = InfoPanel(isOpen: true)
        panel.move(open: false, at: 0)
        panel.tick(at: 0.02)
        panel.drag(lift: 0, over: 400)
        #expect(panel.progress >= 0.5)
        #expect(InfoPanel.opens(at: panel.progress, velocity: 0), "손을 뗀 것으로 다루면 다시 열린다")

        panel.cancelDrag(at: 1)
        #expect(!panel.isOpen)
        #expect(panel.dragProgress == nil)
        #expect(panel.isMoving)
        // 취소 뒤에 오는 손 뗌 알림은 할 일이 없다.
        panel.endDrag(velocity: 0)
        #expect(!panel.isOpen)
        panel.tick(at: 10)
        #expect(panel.progress == 0)
        #expect(!panel.isMoving)
    }

    @Test("닫힌 데서 올리던 끌기를 거둘 때, 반을 넘겼어도 닫혀야 하고 끌지 않았으면 그대로여야 한다")
    func cancelsLift() {
        var panel = InfoPanel()
        panel.cancelDrag(at: 0)
        #expect(!panel.isMoving)

        panel.drag(lift: 300, over: 400)
        panel.cancelDrag(at: 0)
        #expect(!panel.isOpen)
        panel.tick(at: 10)
        #expect(panel.progress == 0)
    }

    @Test("거리를 모를 때, 끌어도 자리가 바뀌지 않아야 한다")
    func ignoresZeroDistance() {
        var panel = InfoPanel()
        panel.drag(lift: 100, over: 0)
        panel.endDrag(velocity: 0)
        #expect(!panel.isOpen)
    }

    @Test("정보가 열린 채 놓을 때, 빠르게 내렸으면 얼마나 올려 봤든 닫고 천천히 내렸으면 스크롤로 둬야 한다", arguments: [
        // 정보 안에서 스크롤만 했다(기본 높이 아래로는 내리지 않았다).
        (pulled: 0.0, velocity: -InfoPanel.closingFlickSpeed, release: InfoPanel.Release.close),
        (pulled: 0.0, velocity: -3_000.0, release: .close),
        (pulled: 0.0, velocity: -999.0, release: .scroll),
        (pulled: 0.0, velocity: -400.0, release: .scroll),
        (pulled: 0.0, velocity: 0.0, release: .scroll),
        (pulled: 0.0, velocity: 2_000.0, release: .scroll),
        // 기본 높이 아래로 내렸다. 사진만인 자리로 끌 때처럼 반을 넘었거나 튕겼는지로 정한다.
        (pulled: 50.0, velocity: 0.0, release: .open),
        (pulled: 199.0, velocity: 0.0, release: .open),
        (pulled: 201.0, velocity: 0.0, release: .close),
        (pulled: 50.0, velocity: -InfoPanel.flickSpeed, release: .close),
        (pulled: 300.0, velocity: InfoPanel.flickSpeed, release: .open),
        (pulled: 5.0, velocity: -1_500.0, release: .close),
    ])
    func releasesOpenScroll(pulled: CGFloat, velocity: CGFloat, release: InfoPanel.Release) {
        #expect(InfoPanel.release(pulled: pulled, over: 400, velocity: velocity) == release)
    }

    @Test("거리를 모를 때, 천천히 내렸으면 스크롤로 두고 빠르게 내렸으면 닫아야 한다")
    func releasesWithoutDistance() {
        #expect(InfoPanel.release(pulled: 50, over: 0, velocity: 0) == .scroll)
        #expect(InfoPanel.release(pulled: 50, over: 0, velocity: -2_000) == .close)
    }

    @Test("기본 높이 아래로 내렸다가 놓을 때, 내린 만큼 사진이 커졌다가 닫히거나 기본 높이로 돌아와야 한다")
    func pullsBelowOpen() {
        var panel = InfoPanel(isOpen: true)
        panel.drag(lift: -100, over: 400)
        #expect(panel.progress == 0.75)
        // 다시 올라오면 기본 높이에 멈추고 그 위는 스크롤이 받는다.
        panel.drag(lift: 0, over: 400)
        #expect(panel.progress == 1)
        panel.settle(.scroll)
        #expect(panel.isOpen)
        #expect(panel.dragProgress == nil)

        panel.drag(lift: -300, over: 400)
        panel.settle(InfoPanel.release(pulled: 300, over: 400, velocity: 0))
        #expect(!panel.isOpen)
        #expect(panel.progress == 0)
    }

    @Test("더 올려 본 채 닫을 때, 스크롤을 되돌린 만큼 위로 옮겨 그렸다가 닫히면 0으로 돌아와야 한다")
    func keepsPlaceWhileClosing() {
        var panel = InfoPanel(isOpen: true)
        #expect(panel.shift == 0)
        panel.keepPlace(scrolledBack: 640)
        #expect(panel.shift == 640)
        #expect(panel.isOpen)
        panel.close()
        #expect(panel.shift == 0)
        #expect(!panel.isOpen)
        panel.keepPlace(scrolledBack: -10)
        #expect(panel.shift == 0)
    }
}

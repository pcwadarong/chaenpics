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

    @Test("거리를 모를 때, 끌어도 자리가 바뀌지 않아야 한다")
    func ignoresZeroDistance() {
        var panel = InfoPanel()
        panel.drag(lift: 100, over: 0)
        panel.endDrag(velocity: 0)
        #expect(!panel.isOpen)
    }
}

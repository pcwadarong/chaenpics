import CoreGraphics
import Testing
@testable import Chaenpics

/// 위젯 썸네일을 어디서 자르는지.
struct WidgetCropTests {
    private let wide = WidgetSupplier.wideSize.width / WidgetSupplier.wideSize.height

    @Test("찾은 곳이 없으면 가운데를 가장 크게 잘라야 한다")
    func centerWithoutFocus() {
        #expect(WidgetCrop.rect(in: CGSize(width: 1200, height: 1600), aspect: 1, focus: nil)
            == CGRect(x: 0, y: 200, width: 1200, height: 1200))
        #expect(WidgetCrop.rect(in: CGSize(width: 1600, height: 1067), aspect: 1, focus: nil)
            == CGRect(x: 266.5, y: 0, width: 1067, height: 1067))
    }

    @Test("세로 사진의 위쪽 얼굴은 중간 위젯의 가로 썸네일 안에 들어와야 한다")
    func keepsFaceInWideCrop() {
        let face = CGRect(x: 450, y: 250, width: 300, height: 360)
        let crop = WidgetCrop.rect(in: CGSize(width: 1200, height: 1600), aspect: wide, focus: face)
        #expect(crop.width == 1200)
        #expect(abs(crop.width / crop.height - wide) < 0.001)
        #expect(crop.contains(face))
        // 가운데만 자르면 얼굴이 잘린다.
        #expect(!WidgetCrop.rect(in: CGSize(width: 1200, height: 1600), aspect: wide, focus: nil).contains(face))
    }

    @Test("찾은 곳이 끝에 붙어 있으면 자르는 상자가 사진 밖으로 나가지 않아야 한다")
    func staysInsideImage() {
        let size = CGSize(width: 1200, height: 1600)
        let top = WidgetCrop.rect(in: size, aspect: wide, focus: CGRect(x: 0, y: 0, width: 50, height: 50))
        #expect(top.minY == 0)
        let bottomRight = WidgetCrop.rect(in: size, aspect: 1, focus: CGRect(x: 1150, y: 1550, width: 50, height: 50))
        #expect(bottomRight.maxY == 1600)
        #expect(bottomRight.maxX == 1200)
    }

    @Test("가로 썸네일보다 더 긴 파노라마는 높이를 다 쓰고 옆을 잘라야 한다")
    func panorama() {
        let crop = WidgetCrop.rect(in: CGSize(width: 1600, height: 400), aspect: wide, focus: nil)
        #expect(crop.height == 400)
        #expect(abs(crop.midX - 800) < 0.001)
    }
}

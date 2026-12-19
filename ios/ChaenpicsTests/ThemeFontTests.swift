import Testing
import UIKit
@testable import Chaenpics

struct ThemeFontTests {
    @Test(
        "앱이 실행되었을 때, 번들 글꼴은 시스템 글꼴로 바뀌지 않고 적어 둔 이름으로 조회되어야 한다",
        arguments: [Theme.FontName.title, Theme.FontName.meta]
    )
    func bundledFontResolves(name: String) throws {
        let font = try #require(UIFont(name: name, size: 12))
        #expect(font.fontName == name)
    }
}

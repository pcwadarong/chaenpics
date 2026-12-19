import Foundation

/// 화면에 보이는 개수와 용량. 기기 언어와 상관없이 같은 모양으로 쓴다.
extension Int {
    /// "1,842"
    var countText: String {
        formatted(.number.locale(.korean))
    }

    /// "1,842장"
    var photoCountText: String { "\(countText)장" }

    /// "186.4GB". 시스템 형식은 소수 자릿수를 정할 수 없어 직접 만든다.
    var byteText: String {
        var amount = Double(self) / 1_000
        var units = ["KB", "MB", "GB", "TB"][...]
        // 999.95부터는 반올림하면 "1,000.0"이 되므로 다음 단위로 넘긴다.
        while amount >= 999.95, units.count > 1 {
            amount /= 1_000
            units.removeFirst()
        }
        return amount.formatted(.number.precision(.fractionLength(1)).locale(.korean)) + units.first!
    }
}

private extension Locale {
    static let korean = Locale(identifier: "ko_KR")
}

import Foundation

/// 업로드 설정. 기기에만 둔다(서버에 보낼 이유가 없는 이 폰의 사정이다).
enum UploadSettings {
    /// `@AppStorage`도 같은 키를 쓴다.
    static let wifiOnlyKey = "upload.wifiOnly"
    /// 처음에는 와이파이에서만 올린다(#15). 원본은 크고 셀룰러 요금이 든다.
    static let wifiOnlyDefault = true

    static var wifiOnly: Bool {
        UserDefaults.standard.object(forKey: wifiOnlyKey) as? Bool ?? wifiOnlyDefault
    }
}

import Foundation

/// 파일의 바이트에서 위치를 적은 흔적을 찾는다. iOS가 읽어 주지 않는 곳에 남은 위치를 놓치지 않으려고 쓴다.
/// 사진 뒤에 붙은 움직이는 사진의 영상, 카메라 회사가 따로 넣은 정보, 정보를 바꾼 뒤 파일 안에 남은 예전 값이 그렇다.
enum LocationMarkers {
    private static let names = ["GPSLatitude", "GPSLongitude", "GPSCoordinates", "GpsLatitude", "GpsLongitude", "location.ISO6709"]
        .map { Data($0.utf8) }
    /// 동영상에서 위치가 들어가는 상자의 이름. `©xyz`, 3GPP, GoPro 순이다.
    private static let boxTypes = [Data([0xA9, 0x78, 0x79, 0x7A]), Data("loci".utf8), Data("gpmd".utf8), Data("GPMF".utf8)]

    /// EXIF의 위치 표가 시작하는 모양. 첫 칸이 북위(N)나 남위(S)다. 바이트 순서는 파일마다 둘 중 하나다.
    private static let exifTables = Data("NS".utf8).flatMap { hemisphere in
        [Data([0, 1, 0, 2, 0, 0, 0, 2, hemisphere, 0]), Data([1, 0, 2, 0, 2, 0, 0, 0, hemisphere, 0])]
    }

    static func isFound(in data: Data) -> Bool {
        (names + exifTables).contains { data.range(of: $0) != nil } || boxTypes.contains { hasBox($0, in: data) }
    }

    /// 네 글자는 압축된 화면 안에도 우연히 나온다. 상자라면 앞의 네 바이트가 크기라서, 64KB보다 작은 것만 센다.
    private static func hasBox(_ type: Data, in data: Data) -> Bool {
        var start = data.startIndex
        while let found = data.range(of: type, in: start..<data.endIndex) {
            if found.lowerBound >= data.startIndex + 4 {
                let size = data[found.lowerBound - 4..<found.lowerBound].reduce(0) { $0 << 8 | Int($1) }
                if (8...0xFFFF).contains(size) { return true }
            }
            start = found.upperBound
        }
        return false
    }
}

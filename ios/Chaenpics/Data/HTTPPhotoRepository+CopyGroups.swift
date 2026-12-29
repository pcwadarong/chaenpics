import Foundation

extension HTTPPhotoRepository {
    /// `/sync`에 들지 않는 값이라 받아 둔 목록이 아니라 서버에 바로 묻는다. 정리 탭을 열거나 다시 읽을 때마다 부른다.
    /// 404면 아직 이 주소가 없는 서버(배포 전)라 nil이다. 다 올린 방법 번호보다 옛 번호의 짝은 서버가 빼고 준다(`copyMethod`).
    func copyGroups() async throws -> CopyGroups? {
        struct Answer: Decodable {
            struct Group: Decodable { let pairs: [CopyPair] }
            let groups: [Group]
            let truncated: Bool
        }
        let (status, data) = try await client.exchange(
            .get, "/copy-groups", query: [URLQueryItem(name: "min_method", value: String(await copyMethod()))]
        )
        if status == 404 { return nil }
        let answer: Answer = try APIClient.decode(status: status, data: data)
        return CopyGroups(pairs: answer.groups.flatMap(\.pairs), truncated: answer.truncated)
    }
}

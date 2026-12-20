import Foundation

enum FolderSort: CaseIterable {
    case recent, name

    var label: String {
        switch self {
        case .recent: "최근 수정순"
        case .name: "이름순"
        }
    }
}

extension [FolderCard] {
    func sorted(by sort: FolderSort) -> [FolderCard] {
        switch sort {
        case .recent: sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
        case .name:
            sorted {
                switch $0.folder.name.localizedStandardCompare($1.folder.name) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: $0.id < $1.id
                }
            }
        }
    }
}

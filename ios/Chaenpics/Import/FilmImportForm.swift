import Foundation
import Observation

/// 필름 스캔 묶음을 가져오기 전에 롤 번호, 필름 종류, 찍은 날, 넣을 폴더를 정한다.
/// 미리 채우는 값은 `FilmScanDefaults`가 정한다. 잘못 묶인 사진은 빼서 일반 사진으로 같이 가져온다.
@MainActor @Observable
final class FilmImportForm: Identifiable {
    /// 서버에서 읽은 것. 받지 못하면 미리 채우지 않고 받은 편지함에 넣는다.
    struct Library: Sendable {
        let photos: [Photo]
        let folders: [Folder]
        let inboxId: Folder.ID
    }

    /// 가져오기를 누를 때 큐에 넣을 것. 필름 사진이 앞, 빼낸 사진이 뒤다.
    struct Plan: Equatable {
        let film: [(asset: LibraryAsset, info: FilmScanInfo)]
        let plain: [LibraryAsset]

        var assets: [LibraryAsset] { film.map(\.asset) + plain }
        var filmInfo: [LibraryAsset.ID: FilmScanInfo] {
            Dictionary(film.map { ($0.asset.id, $0.info) }, uniquingKeysWith: { first, _ in first })
        }

        static func == (lhs: Plan, rhs: Plan) -> Bool {
            lhs.assets == rhs.assets && lhs.film.map(\.info) == rhs.film.map(\.info)
        }
    }

    /// 찍은 날 칸 중 달력을 열어 둔 것.
    enum DayField: Hashable { case first, last }

    let id = UUID()
    private(set) var batch: FilmScanBatch
    /// 뺀 사진. 뺀 순서다.
    private(set) var removed: [FilmScanBatch.Item] = []
    var rollNo: String
    /// 이 앱에 입력했던 필름 종류. 최근에 쓴 것이 앞이다.
    let recentStocks: [String]
    /// 고른 칩. 직접 적는 중이면 nil이다.
    private(set) var pickedStock: String?
    var typedStock = ""
    private(set) var isTypingStock = false
    /// 찍은 곳 기준의 날("2026-10-01"). 끝이 없으면 하루다.
    private(set) var firstDay: String?
    private(set) var lastDay: String?
    var editingDay: DayField?
    /// 바꾸기로 고른 폴더. 고르기 전에는 날짜에 맞춰 추천이 바뀐다.
    private(set) var chosenFolderId: Folder.ID?

    private let assetsById: [LibraryAsset.ID: LibraryAsset]
    private let library: Library?
    let tree: FolderTree?

    init(batch: FilmScanBatch, assets: [LibraryAsset], library: Library?) {
        self.batch = batch
        assetsById = Dictionary(assets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.library = library
        tree = library.map { FolderTree(folders: $0.folders, photos: $0.photos) }
        let photos = library?.photos ?? []
        rollNo = library == nil ? "" : FilmScanDefaults.nextRollNo(after: photos) ?? ""
        recentStocks = FilmScanDefaults.recentFilmStocks(in: photos)
        pickedStock = recentStocks.first
    }

    // MARK: 사진

    var count: Int { batch.items.count }

    func remove(_ id: FilmScanBatch.Item.ID) {
        guard let item = batch.items.first(where: { $0.id == id }) else { return }
        batch = batch.removing(id)
        removed.append(item)
    }

    /// 뺀 사진을 다시 넣는다. 파일 이름 순서 자리로 돌아간다.
    func restore(_ id: FilmScanBatch.Item.ID) {
        guard let item = removed.first(where: { $0.id == id }) else { return }
        removed.removeAll { $0.id == id }
        batch = FilmScanBatch(items: (batch.items + [item]).sorted(by: FilmScanBatch.Item.fileOrder))
    }

    // MARK: 필름

    var filmStock: String? {
        let name = (isTypingStock ? typedStock : pickedStock ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// 고른 칩을 다시 누르면 고르지 않은 것으로 돌아간다.
    func pickStock(_ name: String) {
        isTypingStock = false
        pickedStock = pickedStock == name ? nil : name
    }

    func typeStock() {
        isTypingStock = true
        pickedStock = nil
    }

    // MARK: 찍은 날

    /// 시작보다 이른 끝을 고르면 시작도 그날로, 끝보다 늦은 시작을 고르면 끝도 그날로 옮긴다.
    func setDay(_ day: String, for field: DayField) {
        switch field {
        case .first:
            firstDay = day
            if let lastDay, lastDay < day { self.lastDay = day }
        case .last:
            lastDay = day
            if firstDay.map({ $0 > day }) ?? true { firstDay = day }
        }
    }

    func clearDays() {
        firstDay = nil
        lastDay = nil
        editingDay = nil
    }

    var dayRange: ClosedRange<String>? {
        guard let firstDay else { return nil }
        return firstDay...(lastDay ?? firstDay)
    }

    /// 사진마다의 날. 파일 순서다. 날을 고르지 않았으면 nil이다.
    var days: [String]? {
        guard let dayRange else { return nil }
        return FilmScanDates.days(count: count, from: dayRange.lowerBound, through: dayRange.upperBound)
    }

    // MARK: 폴더

    /// 같은 날 찍은 사진이 가장 많은 폴더. 날을 고르지 않았거나 그런 폴더가 없으면 nil이다.
    var suggestedFolder: Folder? {
        guard let library, let dayRange else { return nil }
        return FilmScanDefaults.suggestedFolderIds(for: dayRange, in: library.photos, inboxId: library.inboxId)
            .lazy.compactMap { self.tree?.folder($0) }.first
    }

    /// 넣을 폴더. 고른 것, 추천, 받은 편지함 순서다. 서버 목록이 없으면 nil이고 받은 편지함에 넣는다.
    var folder: Folder? {
        if let chosenFolderId, let folder = tree?.folder(chosenFolderId) { return folder }
        return suggestedFolder ?? library.flatMap { tree?.folder($0.inboxId) }
    }

    var isFolderSuggested: Bool { chosenFolderId == nil && suggestedFolder != nil }

    var folderPath: String { folder.flatMap { tree?.pathText(to: $0) } ?? "받은 편지함" }

    func chooseFolder(_ folder: Folder) { chosenFolderId = folder.id }

    // MARK: 가져오기

    /// 큐에 넣을 것. 필름 사진이 하나도 없으면 nil이다.
    var plan: Plan? {
        let days = days
        guard !batch.items.isEmpty, days == nil || days?.count == count else { return nil }
        let frames = days.map(FilmScanDates.framesInDay)
        let rollNo = rollNo.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderId = folder?.id
        let film = batch.items.enumerated().compactMap { index, item -> (LibraryAsset, FilmScanInfo)? in
            guard let asset = assetsById[item.id] else { return nil }
            return (asset, FilmScanInfo(
                rollNo: rollNo.isEmpty ? nil : rollNo, filmStock: filmStock,
                takenDay: days?[index], frameInDay: frames?[index] ?? 0, folderId: folderId
            ))
        }
        return Plan(film: film.map { (asset: $0.0, info: $0.1) }, plain: removed.compactMap { assetsById[$0.id] })
    }
}

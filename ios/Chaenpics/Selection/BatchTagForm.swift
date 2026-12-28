import Observation

/// 고른 사진에 붙이고 뗄 태그를 고르는 시트. 고른 것은 한꺼번에 저장해 한 번에 되돌린다.
@MainActor @Observable
final class BatchTagForm: Identifiable {
    /// 고른 사진 중 몇 장에 붙어 있는지.
    enum Coverage: Equatable {
        case none, some(Int), all
    }

    /// 아무 사진에도 붙지 않은 태그까지. 시트에서 새로 만든 태그도 들어온다.
    private(set) var tags: [Tag]
    let picker: BatchPicker
    /// 붙일 태그는 true, 뗄 태그는 false. 없으면 지금 그대로 둔다.
    private var choices: [Tag.ID: Bool] = [:]

    init(photos: [Photo], tags: [Tag], tagIds: [Photo.ID: Set<Tag.ID>], editor: PhotoEditor) {
        self.tags = tags
        picker = BatchPicker(photos: photos, tagIds: tagIds, editor: editor)
    }

    var title: String { "\(picker.photos.count.photoCountText) 태그" }

    /// 저장하고 나면 몇 장에 붙어 있을지.
    func coverage(of tag: Tag) -> Coverage {
        if let isOn = choices[tag.id] { return isOn ? .all : .none }
        return savedCoverage(of: tag)
    }

    private func savedCoverage(of tag: Tag) -> Coverage {
        let count = picker.photos.count { picker.tagIds[$0.id]?.contains(tag.id) == true }
        return count == 0 ? .none : count == picker.photos.count ? .all : .some(count)
    }

    /// 서버는 한 번에 바꾸는 태그 수를 제한한다. 나눠 보내면 한 번에 되돌릴 수 없다.
    var isFull: Bool { choices.count >= maxTagsPerEdit }

    func canToggle(_ tag: Tag) -> Bool { picker.canPick && (!isFull || choices[tag.id] != nil) }

    /// 누를 때마다 붙이기와 떼기를 오간다. 일부에만 붙은 태그는 모두 붙이기, 모두 떼기, 그대로의 순서다.
    func toggle(_ tag: Tag) {
        guard canToggle(tag) else { return }
        choices[tag.id] = switch (savedCoverage(of: tag), choices[tag.id]) {
        case (.none, nil), (.some, nil): true
        case (.all, nil), (.some, true): false
        case (_, true), (_, false): nil
        }
        pickChoices()
    }

    /// 새로 만들었거나 비슷한 이름에서 고른 태그를 모두 붙일 것으로 둔다. 이미 모두 붙어 있으면 그대로 두고 떼지는 않는다.
    func pickOn(_ tag: Tag) {
        if !tags.contains(where: { $0.id == tag.id }) { tags = (tags + [tag]).inChipOrder }
        guard canToggle(tag) else { return }
        choices[tag.id] = savedCoverage(of: tag) == .all ? nil : true
        pickChoices()
    }

    private func pickChoices() {
        picker.pick(choices.isEmpty ? nil : .tags(
            adding: tags.filter { choices[$0.id] == true }, removing: tags.filter { choices[$0.id] == false }
        ))
    }
}

import Foundation
import Observation

/// 이름을 정할 대상.
enum NamingSubject: Hashable {
    case face(UnknownFace)
    case person(Tag)
    case newPet

    var kind: Tag.Kind {
        switch self {
        case .face: .person
        case .person(let tag): tag.kind
        case .newPet: .pet
        }
    }

    /// 이름을 바꾸는 사람. 자기 이름과는 겹치지 않는다.
    var personId: Tag.ID? {
        if case .person(let tag) = self { tag.id } else { nil }
    }
}

/// 합치기 전에 남은 태그를 저장했더니 바뀔 사진의 장 수가 확인한 것과 달라졌다. 합치지 않았다.
struct PersonCountChangedError: Error {
    let count: Int
}

/// 인물 탭과 연결 보기가 읽는 값과, 이름 붙이기, 합치기, 숨기기.
@MainActor @Observable
final class PeopleModel {
    let loader: Loader<People>
    private let repository: any PhotoRepository
    private let editor: PhotoEditor
    private let rejections: NameSuggestionRejections

    init(repository: any PhotoRepository, editor: PhotoEditor, rejections: NameSuggestionRejections = .standard) {
        self.repository = repository
        self.editor = editor
        self.rejections = rejections
        loader = Loader(editor: editor) {
            async let photos = repository.allPhotos()
            async let folders = repository.folders()
            async let tags = repository.tags()
            async let photoTags = repository.photoTags()
            async let faces = repository.faces()
            async let dismissed = repository.dismissedSuggestions()
            let read = try await (photos: photos, folders: folders, tags: tags, photoTags: photoTags, faces: faces, dismissed: dismissed)
            rejections.keep(only: Set(read.faces.map(\.id)))
            let rejected = rejections.all
            // 얼굴 묶기와 닮은 사람 찾기는 얼굴 수의 제곱만큼 걸린다. 화면이 멈추지 않게 메인 액터 밖에서 만든다(`People.clusterNumbers`).
            return await Task.detached(priority: .userInitiated) {
                People(
                    photos: read.photos, folders: read.folders, tags: read.tags, photoTags: read.photoTags,
                    faces: read.faces, dismissed: read.dismissed, rejectedSuggestions: rejected
                )
            }.value
        }
    }

    /// `confirmedCount`는 사용자가 확인한 장 수다. 이름만 바꾸거나 반려동물을 더할 때는 사진이 바뀌지 않아 쓰지 않는다.
    /// 응답을 받지 못했으면 같은 `changeId`로 다시 부른다.
    func save(_ subject: NamingSubject, as name: PersonName, confirmedCount: Int, changeId: PhotoChange.ID) async throws {
        do {
            switch (subject, name) {
            case (.face(let face), _):
                try await saveTagsFirst()
                finish(try await repository.nameFaces(
                    face.faceIds, as: name, confirmedCount: confirmedCount, changeId: changeId
                ))
            case (.person(let person), .new(let name)):
                record([.newTag(try await repository.renamePerson(id: person.id, name: name))])
            case (.person(let person), .existing(let otherId)):
                try await saveTagsFirst()
                if let count = loader.value?.taggedCount(of: person.id).all, count != confirmedCount {
                    throw PersonCountChangedError(count: count)
                }
                finish(try await repository.mergePerson(
                    id: person.id, into: otherId, confirmedCount: confirmedCount, changeId: changeId
                ))
            case (.newPet, .new(let name)):
                record([.newTag(try await repository.createPet(name: name))])
            // 이미 있는 반려동물이라 더할 것이 없다.
            case (.newPet, .existing): break
            }
        } catch PhotoRepositoryError.tagNameTaken(let tag) {
            // 화면에 없던 사람이다. 누구와 겹쳤는지 보여줄 수 있게 목록에 넣는다.
            record([.newTag(tag)])
            throw PhotoRepositoryError.tagNameTaken(tag)
        } catch PhotoRepositoryError.facesChanged {
            // 그사이 다른 기기에서 이름을 붙였다. 시트는 다시 확인하라고 알리고, 뒤의 인물 탭은 지금 얼굴로 다시 그린다.
            reload()
            throw PhotoRepositoryError.facesChanged
        } catch PhotoRepositoryError.savedButPersonMerged {
            reload()
            throw PhotoRepositoryError.savedButPersonMerged
        }
    }

    /// "엄마예요?"에 "아니에요"를 눌렀다. 이 묶음에는 그 사람을 다시 묻지 않는다. 사진과 이름은 바뀌지 않는다.
    func rejectSuggestion(_ tagId: Tag.ID, for face: UnknownFace) {
        rejections.insert(tagId, for: face.faceIds)
        loader.update { $0.apply(.rejectedSuggestion(face.faceIds, tagId)) }
    }

    func setHidden(_ isHidden: Bool, person id: Tag.ID) async throws {
        try await setHidden(isHidden, .hiddenPerson, [id])
    }

    func setHidden(_ isHidden: Bool, face: UnknownFace) async throws {
        try await setHidden(isHidden, .hiddenFace, face.faceIds)
    }

    private func setHidden(_ isHidden: Bool, _ kind: DismissedSuggestion.Kind, _ ids: Set<String>) async throws {
        do {
            try await repository.setHidden(isHidden, kind: kind, targetIds: ids)
        } catch PhotoRepositoryError.facesChanged {
            // 숨기려던 얼굴에 그사이 이름이 붙었다. 아무것도 숨기지 않았으니 지금 얼굴로 다시 그린다.
            reload()
            throw PhotoRepositoryError.facesChanged
        }
        loader.update { $0.apply(.hidden(kind, ids, isHidden)) }
    }

    /// 저장하지 못한 선택을 남겨 두고 사람을 합치거나 되돌리면, 그 선택이 없어진 사람이나 고르지 않은 사람에게 저장된다.
    private func saveTagsFirst() async throws {
        try await editor.saveUnsavedTags()
        loader.applySavedEdits()
    }

    private func finish(_ change: PersonChange) {
        var choices = [change.tag.id: true]
        if let merged = change.merged { choices[merged.id] = false }
        record([.newTag(change.tag)] + change.photoIds.map { .tags($0, choices) })
        loader.update {
            $0.apply(.faces(change.faceIds, change.tag.id))
            if let merged = change.merged { $0.apply(.removed(merged.id)) }
        }
        editor.keep(change)
    }

    /// 얼굴에 붙이며 만든 이름은, 그 뒤에 다른 사진에도 붙였으면 남고 아니면 함께 없어진다.
    func undo(_ change: PersonChange) async throws {
        try await saveTagsFirst()
        let photoTags: [PhotoTag]
        do {
            photoTags = try await repository.undoChange(id: change.id, confirmedCount: change.photoIds.count).photoTags ?? []
        } catch PhotoRepositoryError.alreadyUndone {
            // 되돌린 뒤에 응답만 받지 못한 경우다. 두 사람이 함께 나온 사진을 구별하려면 저장된 태그가 필요하다.
            photoTags = try await repository.photoTags()
        }
        let stored = Set(photoTags)
        let tagIds = [change.tag.id, change.merged?.id].compactMap(\.self)
        record((change.merged.map { [.newTag($0)] } ?? []) + change.photoIds.map { photoId in
            .tags(photoId, Dictionary(uniqueKeysWithValues: tagIds.map {
                ($0, stored.contains(PhotoTag(photoId: photoId, tagId: $0)))
            }))
        })
        loader.update {
            $0.apply(.faces(change.faceIds, change.merged?.id))
            if let merged = change.merged { $0.apply(.hidden(.hiddenPerson, [merged.id], change.wasMergedHidden)) }
        }
        editor.forget(change)
        // 되돌리기는 끝났다. 이름이 남았는지 읽지 못해도 실패로 알리지 않고, 다음에 읽을 때 맞춘다.
        if let tags = try? await repository.tags(), !tags.contains(where: { $0.id == change.tag.id }) {
            loader.update { $0.apply(.removed(change.tag.id)) }
        }
    }

    /// 그 뒤에 이름을 바꿨으면 바꾼 이름이다.
    func currentName(of tag: Tag) -> String { loader.value?.person(tag.id)?.tag.name ?? tag.name }

    func reload() { Task { await loader.load() } }

    private func record(_ edits: [SavedEdit]) {
        editor.record(edits)
        loader.applySavedEdits()
    }
}

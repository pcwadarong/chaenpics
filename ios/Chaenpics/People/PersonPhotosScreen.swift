import SwiftUI

/// 한 사람이나 반려동물이 나온 사진을 폴더와 상관없이 모은다.
struct PersonPhotosScreen: View {
    let id: Tag.ID
    let model: PeopleModel
    let repository: any PhotoRepository
    let open: (PeopleRoute) -> Void
    let didMerge: (Tag.ID) -> Void

    @State private var isEditing = false

    var body: some View {
        let person = model.loader.value?.person(id)

        SubScreen(
            title: person?.tag.name ?? "", tab: .people, meta: person?.photoCount.photoCountText,
            metaBadge: model.loader.value?.isHidden(id) == true ? "숨김" : nil
        ) {
            if person != nil {
                Button("이름 · 숨기기") { isEditing = true }
                    .buttonStyle(OutlineButtonStyle(height: 36, typeface: .body(Theme.Fonts.label)))
            }
        } content: {
            LoadableView(loader: model.loader, failureMessage: "사진을 불러오지 못했어요") { people in
                let photos = people.photos(of: id)
                if let person = people.person(id), !photos.isEmpty {
                    PhotoGrid(photos: photos, repository: repository, editCount: model.loader.appliedEditCount) {
                        open(.photo($0.id, in: photos.map(\.id), from: person.tag.name))
                    }
                } else {
                    MessageText(people.person(id) == nil ? "목록에서 없어진 이름이에요" : "아직 사진이 없어요. 사진 정보의 태그에서 붙일 수 있어요")
                }
            }
        }
        .sheet(isPresented: $isEditing) {
            if let person {
                NamingSheet(
                    subject: .person(person.tag), name: person.tag.name, model: model, repository: repository, didMerge: didMerge
                )
            }
        }
    }
}

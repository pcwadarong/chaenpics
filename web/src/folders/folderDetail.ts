import type { Folder, Photo, Tag } from "../api/types.ts";
import { byteText, countText, photoCountText, subjectParticle } from "../library/format.ts";
import { chipOrder, folderIdsUnder, type Library, newestFirst } from "../library/library.ts";

/** 고른 칩. 여러 개를 고르면 모두 맞는 사진만 남는다. */
export type PhotoFilter = { favoritesOnly: boolean; tagIds: ReadonlySet<string> };

export const NO_FILTER: PhotoFilter = { favoritesOnly: false, tagIds: new Set() };

const isEmpty = (filter: PhotoFilter) => !filter.favoritesOnly && filter.tagIds.size === 0;

/** 폴더 안 화면에 보여줄 값. 앱의 `FolderDetail`과 같은 규칙이다. */
export type FolderDetail = {
  folder: Folder;
  /** 바로 아래 폴더. */
  subfolders: { folder: Folder; photoCount: number }[];
  /** "폴더 2 · 376장 · 2.8GB". 장 수와 용량은 하위 폴더까지 합친 값이다. */
  meta: string;
  /** 하위 폴더까지의 사진에 붙은 태그. 사람과 반려동물이 먼저, 같은 종류 안에서는 많이 붙은 태그가 먼저다. */
  tags: Tag[];
  /** 거르기 칩 줄(전체, ★, 태그)을 그릴지. 앱처럼 하위 폴더까지 사진이 하나라도 있으면 태그가 없어도 그린다. */
  showsChips: boolean;
  /** 그리드에 놓을 사진. 최근 날짜가 먼저다. */
  photos: Photo[];
  /** 그리드 위에 적는 장 수. 제목 아래의 장 수와 다를 때만 무엇을 센 값인지 함께 적는다. */
  countText: string | null;
  /** 그리드가 비었을 때의 글. */
  emptyText: string;
};

/**
 * 평소에는 이 폴더에 바로 든 사진만, 칩을 하나라도 고르면 하위 폴더까지 찾는다(docs/PLAN.md "보여주는 사진의 범위").
 * 다시 읽은 뒤 칩이 사라진 태그는 거르는 데 쓰지 않는다. 화면에 고른 것이 없는데 사진이 줄어 있으면 안 된다.
 */
export function folderDetail(library: Library, folder: Folder, filter: PhotoFilter): FolderDetail {
  const scope = folderIdsUnder(library, folder.id);
  const all = newestFirst(library.photos.filter((photo) => scope.has(photo.folder_id)));
  const tagIdsOf = (photo: Photo) => library.tagIdsByPhoto.get(photo.id) ?? new Set<string>();

  const countByTag = new Map<string, number>();
  for (const photo of all) for (const id of tagIdsOf(photo)) countByTag.set(id, (countByTag.get(id) ?? 0) + 1);
  const tags = library.tags
    .filter((tag) => countByTag.has(tag.id))
    .toSorted(
      (a, b) =>
        chipOrder(a.kind) - chipOrder(b.kind) || (countByTag.get(b.id) ?? 0) - (countByTag.get(a.id) ?? 0) || (a.id < b.id ? -1 : 1),
    );
  const shown: PhotoFilter = {
    favoritesOnly: filter.favoritesOnly,
    tagIds: new Set(tags.map((tag) => tag.id).filter((id) => filter.tagIds.has(id))),
  };

  const photos = isEmpty(shown)
    ? all.filter((photo) => photo.folder_id === folder.id)
    : all.filter((photo) => (!shown.favoritesOnly || photo.favorite) && [...shown.tagIds].every((id) => tagIdsOf(photo).has(id)));
  const hasPhotosInSubfolders = all.some((photo) => photo.folder_id !== folder.id);

  const subfolderCount = scope.size - 1;
  const bytes = all.reduce((sum, photo) => sum + photo.bytes, 0);
  const meta = [
    ...(subfolderCount === 0 ? [] : [`폴더 ${countText(subfolderCount)}`]),
    photoCountText(all.length),
    ...(all.length === 0 ? [] : [byteText(bytes)]),
  ].join(" · ");

  let count: string | null;
  if (isEmpty(shown)) {
    count = hasPhotosInSubfolders && photos.length > 0 ? `이 폴더에 바로 든 사진 · ${photoCountText(photos.length)}` : null;
  } else {
    count = `${summary(tags, shown)} · ${photoCountText(photos.length)}${hasPhotosInSubfolders ? " · 하위 폴더 포함" : ""}`;
  }

  return {
    folder,
    subfolders: (library.childrenOf.get(folder.id) ?? []).map((child) => ({
      folder: child,
      photoCount: photoCountUnder(library, child.id),
    })),
    meta,
    tags,
    showsChips: all.length > 0,
    photos,
    countText: count,
    emptyText:
      all.length === 0
        ? "아직 사진이 없어요"
        : isEmpty(shown)
          ? `사진 ${photoCountText(all.length)}은 모두 하위 폴더에 있어요`
          : "조건에 모두 맞는 사진이 없어요",
  };
}

/** 하위 폴더까지 합친 장 수. 폴더 나무와 하위 폴더 카드에 적는다. */
export function photoCountUnder(library: Library, folderId: string): number {
  const scope = folderIdsUnder(library, folderId);
  return library.photos.reduce((count, photo) => count + (scope.has(photo.folder_id) ? 1 : 0), 0);
}

/** 거른 조건을 풀어 쓴 글. "콩이 + 엄마가 함께 나온 사진", "즐겨찾기 + 바다 사진" */
function summary(tags: Tag[], filter: PhotoFilter): string {
  const selected = tags.filter((tag) => filter.tagIds.has(tag.id));
  const joined = [...(filter.favoritesOnly ? ["즐겨찾기"] : []), ...selected.map((tag) => tag.name)].join(" + ");
  const allPeople = selected.every((tag) => tag.kind === "person" || tag.kind === "pet");
  if (filter.favoritesOnly || selected.length < 2 || !allPeople) return `${joined} 사진`;
  return `${joined}${subjectParticle(joined)} 함께 나온 사진`;
}

import type { Folder, Photo } from "../api/types.ts";
import { countText, photoCountText } from "../library/format.ts";
import { folderIdsUnder, type Library, takenAt } from "../library/library.ts";

/** 모자이크에 넣는 최대 장 수. 앱의 `FolderCard.coverCount`와 같다. */
export const COVER_COUNT = 3;

/** 첫 화면의 폴더 카드 하나. 앱의 `FolderCard`와 같은 규칙이다. */
export type FolderCard = {
  folder: Folder;
  /** "폴더 3 · 27장", 하위 폴더가 없으면 "6장". 장 수는 하위 폴더까지 합친 값이다. */
  meta: string;
  /** 모자이크에 넣을 사진. 최대 3장, 없으면 빈 배열이다. */
  covers: Photo[];
};

/**
 * 대표 사진은 하위 폴더까지의 사진에서 고른다. 폴더에 정해 둔 대표 사진이 먼저, 나머지는 최근에 찍은 순서다.
 * 날짜 묶음이 아니라 찍은 시각 그대로 견준다(앱의 `FolderCard.coverPhotoIds`). 같은 시각이면 id로 정해 열 때마다 바뀌지 않는다.
 * 휴지통 사진은 서버 목록에 없어서, 정해 둔 대표 사진이 휴지통에 있으면 그다음 사진부터 나온다.
 */
export function folderCard(library: Library, folder: Folder): FolderCard {
  const scope = folderIdsUnder(library, folder.id);
  const photos = library.photos.filter((photo) => scope.has(photo.folder_id));
  const rank = (photo: Photo) => (photo.id === folder.cover_photo_id ? 1 : 0);
  const covers = photos
    .toSorted((a, b) => rank(b) - rank(a) || compare(takenAt(b), takenAt(a)) || compare(b.id, a.id))
    .slice(0, COVER_COUNT);
  const subfolderCount = scope.size - 1;
  return {
    folder,
    meta: subfolderCount === 0 ? photoCountText(photos.length) : `폴더 ${countText(subfolderCount)} · ${photoCountText(photos.length)}`,
    covers,
  };
}

const compare = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);

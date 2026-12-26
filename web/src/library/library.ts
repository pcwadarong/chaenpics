import type { Folder, HiddenEntry, Memo, Photo, PhotoLink, PhotoTag, Tag } from "../api/types.ts";
import { withWeekday } from "./format.ts";

/** 한 번 받은 목록 전부와 찾기 쉽게 만든 색인. 받은 뒤로는 바꾸지 않는다(읽기만 하는 화면이라). */
export type Library = {
  folders: Folder[];
  folderById: Map<string, Folder>;
  childrenOf: Map<string | null, Folder[]>;
  /** 휴지통 사진은 서버가 이미 뺐다. */
  photos: Photo[];
  photoById: Map<string, Photo>;
  /** 묶음 번호마다 휴지통 밖의 사진. 혼자인 사진은 없다. */
  photosByBundle: Map<string, Photo[]>;
  tags: Tag[];
  tagById: Map<string, Tag>;
  tagIdsByPhoto: Map<string, Set<string>>;
  /** 사진 메모만. 최근에 쓴 것이 먼저다. */
  memosByPhoto: Map<string, Memo[]>;
  linksByPhoto: Map<string, PhotoLink[]>;
  hiddenPersonIds: Set<string>;
};

export type LibraryLists = {
  folders: Folder[];
  photos: Photo[];
  tags: Tag[];
  photoTags: PhotoTag[];
  memos: Memo[];
  links: PhotoLink[];
  hidden: HiddenEntry[];
};

export function buildLibrary({ folders, photos, tags, photoTags, memos, links, hidden }: LibraryLists): Library {
  const tagIdsByPhoto = new Map<string, Set<string>>();
  for (const { photo_id, tag_id } of photoTags) {
    const ids = tagIdsByPhoto.get(photo_id) ?? new Set<string>();
    ids.add(tag_id);
    tagIdsByPhoto.set(photo_id, ids);
  }
  const photoMemos = memos.filter((memo) => memo.target_kind === "photo").toSorted((a, b) => compare(b.updated_at, a.updated_at));
  const childrenOf = new Map<string | null, Folder[]>();
  for (const [parentId, children] of Map.groupBy(folders, (folder) => folder.parent_id)) {
    childrenOf.set(
      parentId,
      children.toSorted((a, b) => a.sort_order - b.sort_order || compare(a.id, b.id)),
    );
  }
  return {
    folders,
    folderById: new Map(folders.map((folder) => [folder.id, folder])),
    childrenOf,
    ...photoIndex(photos),
    tags,
    tagById: new Map(tags.map((tag) => [tag.id, tag])),
    tagIdsByPhoto,
    memosByPhoto: Map.groupBy(photoMemos, (memo) => memo.target_id),
    linksByPhoto: Map.groupBy(links, (link) => link.photo_id),
    hiddenPersonIds: new Set(hidden.filter((entry) => entry.kind === "hidden_person").map((entry) => entry.target_id)),
  };
}

const photoIndex = (photos: Photo[]) => ({
  photos,
  photoById: new Map(photos.map((photo) => [photo.id, photo])),
  photosByBundle: Map.groupBy(
    photos.filter((photo) => photo.bundle_id !== null),
    (photo) => photo.bundle_id as string,
  ),
});

/**
 * 사진 목록만 바꾼 라이브러리. 휴지통으로 보내거나 되돌린 뒤 목록을 다시 받지 않고 보던 화면을 그대로 그리려고 쓴다.
 * 태그, 메모, 링크는 휴지통에 있는 사진의 것도 서버 목록에 있어서(api/README.md) 그대로 둔다.
 */
export const withPhotos = (library: Library, photos: Photo[]): Library => ({ ...library, ...photoIndex(photos) });

/** 이 폴더와 그 아래 모든 폴더의 id. 모르는 폴더면 그 id 하나다. */
export function folderIdsUnder(library: Library, folderId: string): Set<string> {
  const ids = new Set<string>([folderId]);
  for (const id of ids) {
    for (const child of library.childrenOf.get(id) ?? []) ids.add(child.id);
  }
  return ids;
}

/** 맨 위 폴더부터 이 폴더까지. 부모를 모르면 아는 데까지만. */
export function folderPath(library: Library, folderId: string): Folder[] {
  const path: Folder[] = [];
  const seen = new Set<string>();
  let folder = library.folderById.get(folderId);
  while (folder !== undefined && !seen.has(folder.id)) {
    seen.add(folder.id);
    path.unshift(folder);
    folder = folder.parent_id === null ? undefined : library.folderById.get(folder.parent_id);
  }
  return path;
}

/** 화면에 보여줄 찍은 시각. 바꾼 값이 있으면 그 값이 먼저다. */
export const takenAt = (photo: Photo) => photo.taken_at_override ?? photo.taken_at_original;

/**
 * 찍은 곳 기준의 날짜. "2026-10-02". 앱의 `Photo.localDay(of:)`와 같다.
 * 브라우저의 시간대로 계산하면 다른 나라에서 열었을 때 찍은 날이 바뀐다.
 */
export function localDay(photo: Photo, time = takenAt(photo)): string {
  return new Date(Date.parse(time) + photo.tz_offset * 60_000).toISOString().slice(0, 10);
}

/** "2026.10.02 14:30". 찍은 곳의 시계. */
export function localTimeText(photo: Photo, time = takenAt(photo)): string {
  const clock = new Date(Date.parse(time) + photo.tz_offset * 60_000).toISOString();
  return `${clock.slice(0, 10).replaceAll("-", ".")} ${clock.slice(11, 16)}`;
}

const compare = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);

/**
 * 최근 날짜가 먼저, 같은 날 안에서는 최근에 찍은 사진이 먼저다(앱의 `FolderDetail`, `PhotoDays`와 같다).
 * 시차가 다른 곳의 사진이 섞이면 찍은 시각의 순서와 날짜의 순서가 다를 수 있어 날짜를 먼저 본다.
 * 시각은 모두 초까지만 있는 UTC 글자라 글자 순서가 시간 순서다.
 */
export function newestFirst(photos: readonly Photo[]): Photo[] {
  return photos
    .map((photo) => ({ photo, day: localDay(photo), time: takenAt(photo) }))
    .toSorted((a, b) => compare(b.day, a.day) || compare(b.time, a.time) || compare(b.photo.id, a.photo.id))
    .map(({ photo }) => photo);
}

export type DaySection = { day: string; title: string; places: string; photos: Photo[] };

/** `newestFirst`로 늘어놓은 사진을 날짜 머리글로 나눈다. 장소는 찍은 순서대로 한 번씩 적는다("애월 · 협재"). */
export function daySections(sorted: readonly Photo[]): DaySection[] {
  const sections: DaySection[] = [];
  for (const photo of sorted) {
    const day = localDay(photo);
    const last = sections.at(-1);
    if (last?.day === day) last.photos.push(photo);
    else sections.push({ day, title: withWeekday(day), places: "", photos: [photo] });
  }
  for (const section of sections) {
    const names = section.photos.toReversed().flatMap((photo) => (photo.place_name === null ? [] : [photo.place_name]));
    section.places = [...new Set(names)].join(" · ");
  }
  return sections;
}

/** 사람과 반려동물이 먼저, 그다음 무엇, 자리, 느낌 순. */
export const chipOrder = (kind: Tag["kind"]) => ({ person: 0, pet: 0, topic: 1, occasion: 2, mood: 3 })[kind];

/**
 * 테스트에 쓰는 목데이터. 앱과 로컬 api의 시드가 읽는 `library.json`을 그대로 읽는다(api/README.md "시드").
 * 같은 파일이라 앱의 테스트(`SearchTests.swift`, `FolderDetailTests.swift`)와 같은 기대값을 쓸 수 있다.
 */
import { readFileSync } from "node:fs";
import type { Folder, HiddenEntry, Memo, Photo, PhotoLink, PhotoTag, Tag } from "../api/types.ts";
import { buildLibrary, type Library, type LibraryLists } from "../library/library.ts";

type MockFile = {
  folders: Folder[];
  /** 목데이터에는 `bundle_id`가 없어서 서버처럼 `null`로 채운다. */
  photos: (Omit<Photo, "bundle_id"> & { bundle_id?: string | null; deleted_at: string | null })[];
  tags: Tag[];
  photo_tags: PhotoTag[];
  memos: Memo[];
  links: PhotoLink[];
  dismissed_suggestions: HiddenEntry[];
};

const file = new URL("../../../ios/Chaenpics/Resources/MockData/library.json", import.meta.url);

/** 서버처럼 휴지통 사진은 뺀 목록. 고칠 수 있게 부를 때마다 새로 만든다. */
export function mockLists(): LibraryLists {
  const mock = JSON.parse(readFileSync(file, "utf8")) as MockFile;
  return {
    folders: mock.folders,
    photos: mock.photos.filter((photo) => photo.deleted_at === null).map((photo) => ({ ...photo, bundle_id: photo.bundle_id ?? null })),
    tags: mock.tags,
    photoTags: mock.photo_tags,
    memos: mock.memos,
    links: mock.links,
    hidden: mock.dismissed_suggestions,
  };
}

export const mockLibrary = (change: (lists: LibraryLists) => void = () => {}): Library => {
  const lists = mockLists();
  change(lists);
  return buildLibrary(lists);
};

export const folder = (name: string, id: string, parentId: string | null = null): Folder => ({
  id,
  parent_id: parentId,
  name,
  sort_order: 9,
  cover_photo_id: null,
  offline_pinned: false,
  updated_at: "2026-12-01T00:00:00Z",
});

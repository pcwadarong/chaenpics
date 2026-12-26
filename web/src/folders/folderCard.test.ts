import { describe, expect, it } from "vitest";
import type { Library } from "../library/library.ts";
import { mockLibrary } from "../testing/mockLibrary.ts";
import { folderCard } from "./folderCard.ts";

/** 기대값은 앱의 `ios/ChaenpicsTests/FolderHomeTests.swift`, `PhotoEditTests.swift`와 같다. */
function card(folderId: string, from: Library = mockLibrary()) {
  const folder = from.folderById.get(folderId);
  if (folder === undefined) throw new Error(`목데이터에 없는 폴더: ${folderId}`);
  return folderCard(from, folder);
}
const coverIds = (folderId: string, from?: Library) => card(folderId, from).covers.map((photo) => photo.id);

describe("첫 화면의 폴더 카드", () => {
  it("폴더에 정해 둔 대표 사진이 있을 때, 그 사진이 맨 앞에 오고 나머지는 최근에 찍은 순서여야 한다", () => {
    expect(coverIds("folder-keep")).toEqual(["photo-56", "photo-55", "photo-57"]);
  });

  it("대표 사진이 휴지통에 있을 때, 모자이크에서 빠지고 다음 사진이 채워야 한다", () => {
    const trashed = mockLibrary((lists) => {
      lists.photos = lists.photos.filter((photo) => photo.id !== "photo-56");
    });
    expect(coverIds("folder-keep", trashed)).toEqual(["photo-55", "photo-57", "photo-58"]);
  });

  it("하위 폴더의 사진도 대표 사진 후보여야 한다", () => {
    const moved = mockLibrary((lists) => {
      lists.photos = lists.photos.map((photo) =>
        photo.id === "photo-41" ? { ...photo, taken_at_override: "2026-12-31T06:04:00Z" } : photo,
      );
    });
    expect(coverIds("folder-travel", moved)[0]).toBe("photo-41");
  });

  it("찍은 시각이 같을 때, 들어온 순서와 상관없이 늘 같은 순서여야 한다", () => {
    const sameTime = (reverse: boolean) =>
      mockLibrary((lists) => {
        lists.photos = lists.photos.map((photo) => ({ ...photo, taken_at_override: "2026-12-01T00:00:00Z" }));
        if (reverse) lists.photos.reverse();
      });
    expect(coverIds("folder-jeju", sameTime(false))).toEqual(coverIds("folder-jeju", sameTime(true)));
  });

  it("사진이 3장보다 적으면 있는 만큼만, 없으면 빈 배열이어야 한다", () => {
    const few = (count: number) =>
      mockLibrary((lists) => {
        const keep = lists.photos.filter((photo) => photo.folder_id === "folder-keep").slice(0, count);
        lists.photos = [...lists.photos.filter((photo) => photo.folder_id !== "folder-keep"), ...keep];
      });
    expect([0, 1, 2].map((count) => coverIds("folder-keep", few(count)).length)).toEqual([0, 1, 2]);
  });

  it("장 수는 하위 폴더까지 합치고, 하위 폴더가 있으면 그 수도 적어야 한다", () => {
    expect(card("folder-travel").meta).toBe("폴더 3 · 27장");
    expect(card("folder-keep").meta).toBe("6장");
  });
});

import { describe, expect, it } from "vitest";
import { daySections, type Library } from "../library/library.ts";
import { mockLibrary } from "../testing/mockLibrary.ts";
import { folderDetail, NO_FILTER, type PhotoFilter } from "./folderDetail.ts";

/** 기대값은 앱의 `ios/ChaenpicsTests/FolderDetailTests.swift`와 같다. */
const library = mockLibrary();

function detail(folderId: string, filter: Partial<PhotoFilter> = {}, from: Library = library) {
  const folder = from.folderById.get(folderId);
  if (folder === undefined) throw new Error(`목데이터에 없는 폴더: ${folderId}`);
  return folderDetail(from, folder, { ...NO_FILTER, ...filter });
}
const ids = (folderId: string, filter: Partial<PhotoFilter> = {}) => detail(folderId, filter).photos.map((photo) => photo.id);

describe("폴더 안", () => {
  it("하위 폴더는 바로 아래 것만 나오고 장 수와 용량은 하위 폴더까지 합쳐야 한다", () => {
    expect(detail("folder-travel").subfolders.map((child) => `${child.folder.name} ${child.photoCount}`)).toEqual(["2026.10 제주 27"]);
    expect(detail("folder-jeju").subfolders.map((child) => `${child.folder.name} ${child.photoCount}`)).toEqual(["1일차 12", "2일차 11"]);
    expect(detail("folder-jeju").meta).toMatch(/^폴더 2 · 27장 · /);
    expect(detail("folder-travel").meta).toMatch(/^폴더 3 · 27장 · /);
    expect(detail("folder-keep").meta).toMatch(/^6장 · /);
  });

  it("칩을 고르지 않았을 때는 바로 든 사진만, 하나라도 고르면 하위 폴더의 사진까지 나와야 한다", () => {
    expect(ids("folder-jeju")).toEqual(["photo-31", "photo-30", "photo-29", "photo-28"]);
    expect(new Set(ids("folder-jeju", { favoritesOnly: true }))).toEqual(
      new Set(["photo-30", "photo-32", "photo-40", "photo-42", "photo-46"]),
    );
    expect(new Set(ids("folder-jeju", { tagIds: new Set(["tag-mom", "tag-kongi"]) }))).toEqual(
      new Set(["photo-30", "photo-34", "photo-40"]),
    );
    expect(ids("folder-travel")).toEqual([]);
    expect(ids("folder-travel", { tagIds: new Set(["tag-mom", "tag-kongi"]) })).toHaveLength(3);
  });

  it("그리드의 장 수가 제목 아래 장 수와 다를 때 무엇을 센 값인지 함께 적어야 한다", () => {
    const people = { tagIds: new Set(["tag-mom", "tag-kongi"]) };
    expect(detail("folder-jeju").countText).toBe("이 폴더에 바로 든 사진 · 4장");
    expect(detail("folder-jeju", people).countText).toBe("콩이 + 엄마가 함께 나온 사진 · 3장 · 하위 폴더 포함");
    expect(detail("folder-jeju-day1").countText).toBeNull();
    expect(detail("folder-jeju-day1", people).countText).toBe("콩이 + 엄마가 함께 나온 사진 · 2장");
    expect(detail("folder-travel").countText).toBeNull();
    expect(detail("folder-travel").emptyText).toBe("사진 27장은 모두 하위 폴더에 있어요");
  });

  it("태그를 여러 개 고르고 즐겨찾기까지 골랐을 때 모두 맞는 사진만 남아야 한다", () => {
    expect(ids("folder-jeju-day1", { tagIds: new Set(["tag-kongi"]) })).toHaveLength(5);
    expect(ids("folder-jeju-day1", { tagIds: new Set(["tag-kongi", "tag-sea"]) })).toEqual(["photo-38", "photo-34", "photo-32"]);
    expect(ids("folder-jeju-day1", { favoritesOnly: true, tagIds: new Set(["tag-kongi", "tag-sea"]) })).toEqual(["photo-32"]);
    expect(ids("folder-jeju-day1", { tagIds: new Set(["tag-food", "tag-sea"]) })).toEqual([]);
  });

  it("칩은 하위 폴더까지 붙은 태그만, 사람과 반려동물이 먼저이고 많이 붙은 순서로 나와야 한다", () => {
    expect(
      detail("folder-jeju")
        .tags.map((tag) => tag.name)
        .slice(0, 3),
    ).toEqual(["콩이", "엄마", "바다"]);
    expect(detail("folder-blog").tags.map((tag) => tag.name)).toEqual(["지민", "음식", "카페", "거리", "전시", "다시 찍기"]);
    expect(detail("folder-archive").tags).toEqual([]);
  });

  it("태그가 하나도 없는 폴더여도 사진이 있으면 전체와 ★ 칩을 그려야 한다", () => {
    expect(detail("folder-archive").tags).toEqual([]);
    expect(detail("folder-archive").showsChips).toBe(true);
    expect(detail("folder-travel").showsChips).toBe(true);
  });

  it("고른 태그가 칩에 없으면 그 태그로는 거르지 않아야 한다", () => {
    expect(detail("folder-jeju-day1", { tagIds: new Set(["tag-mom", "tag-birthday"]) }).photos).toEqual(
      detail("folder-jeju-day1", { tagIds: new Set(["tag-mom"]) }).photos,
    );
  });
});

describe("날짜 머리글", () => {
  it("하루에 장소가 여러 곳이면 머리글은 하나이고 장소를 찍은 순서로 한 번씩 적어야 한다", () => {
    const sections = daySections(detail("folder-jeju-day1").photos);
    expect(sections.map(({ title, places }) => [title, places])).toEqual([["2026.10.02 금", "애월 · 협재"]]);
    expect(sections[0]?.photos).toHaveLength(12);
    expect(daySections(detail("folder-jeju").photos).at(-1)).toMatchObject({ title: "2026.10.01 목", places: "서울 · 애월" });
  });

  it("태그로 걸렀을 때 머리글에는 남은 사진의 장소만 적어야 한다", () => {
    expect(daySections(detail("folder-jeju-day1", { tagIds: new Set(["tag-sky"]) }).photos).map((section) => section.places)).toEqual([
      "협재",
    ]);
  });

  it("기기가 아니라 찍은 곳의 날짜로 묶고 최근 날짜부터 나와야 한다", () => {
    const inbox = daySections(detail("folder-inbox").photos);
    expect(inbox.map((section) => section.day)).toEqual([
      "2026-12-18",
      "2026-12-17",
      "2026-12-16",
      "2026-12-15",
      "2026-12-14",
      "2026-12-13",
      "2026-12-12",
    ]);
    expect(inbox.find((section) => section.day === "2026-12-14")?.photos.map((photo) => photo.id)).toEqual(["photo-06", "photo-07"]);
    expect(inbox.find((section) => section.day === "2026-12-15")).toMatchObject({ title: "2026.12.15 화", places: "" });
    // 파리에서 22:15에 찍은 사진은 서울로는 다음 날이다.
    const keep = daySections(detail("folder-keep").photos);
    expect(keep.find((section) => section.day === "2026-05-14")?.photos.map((photo) => photo.id)).toEqual(["photo-57"]);
  });

  it("시차가 다른 곳의 사진이 섞였을 때 같은 날짜의 머리글이 두 번 나오지 않아야 한다", () => {
    const mixed = mockLibrary((lists) => {
      const set = (id: string, taken: string, offset: number) => {
        const photo = lists.photos.find((item) => item.id === id);
        if (photo === undefined) throw new Error(id);
        Object.assign(photo, { taken_at_original: taken, taken_at_override: null, tz_offset: offset });
      };
      set("photo-55", "2026-09-12T14:00:00Z", 0);
      set("photo-56", "2026-09-12T15:00:00Z", 540);
      set("photo-57", "2026-09-12T16:00:00Z", 0);
    });
    const days = daySections(detail("folder-keep", {}, mixed).photos).map((section) => section.day);
    expect(new Set(days).size).toBe(days.length);
  });
});

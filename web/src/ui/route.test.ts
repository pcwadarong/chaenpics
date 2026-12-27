import { describe, expect, it } from "vitest";
import { loadPlace, type Place, placeUrl, readUrl, savePlace } from "./route.ts";

describe("주소", () => {
  it("화면마다 주소가 하나고, 주소에는 id만 있다", () => {
    const search: Place = {
      view: { kind: "search", text: "애월", off: new Set(["m1"]), scopeId: "f1", openedIn: "f1", back: { kind: "home" } },
      photo: null,
    };
    expect(placeUrl({ view: { kind: "home" }, photo: null })).toBe("/");
    expect(
      placeUrl({ view: { kind: "folder", folderId: "a b/c", filter: { favoritesOnly: true, tagIds: new Set(["t"]) } }, photo: null }),
    ).toBe("/folders/a%20b%2Fc");
    expect(placeUrl(search)).toBe("/search");
    expect(placeUrl({ ...search, photo: "p1" })).toBe("/photos/p1");
  });

  it("주소만 있으면 거르기와 검색어 없이 읽는다", () => {
    expect(readUrl("/")).toEqual({ view: { kind: "home" }, photo: null });
    expect(readUrl("/folders/a%20b%2Fc")).toMatchObject({ view: { kind: "folder", folderId: "a b/c", filter: { favoritesOnly: false } } });
    expect(readUrl("/search")).toMatchObject({ view: { kind: "search", text: "" } });
    expect(readUrl("/photos/p1")).toEqual({ photoOnly: "p1" });
  });

  it("모르는 주소와 깨진 주소는 null", () => {
    for (const path of ["/login", "/folders", "/folders/a/b", "/photos/%E0%A4%A", "/api/folders"]) expect(readUrl(path)).toBeNull();
  });
});

describe("히스토리 state", () => {
  it("저장했다 읽으면 같은 곳이다", () => {
    const place: Place = {
      view: {
        kind: "search",
        text: "강아지",
        off: new Set(["m2"]),
        scopeId: null,
        openedIn: "f1",
        back: { kind: "folder", folderId: "f1", filter: { favoritesOnly: false, tagIds: new Set(["t1", "t2"]) } },
      },
      photo: "p9",
    };
    expect(loadPlace(structuredClone(savePlace(place)))).toEqual(place);
  });

  it("다른 모양의 state는 null이라 주소로 다시 읽는다", () => {
    for (const state of [
      null,
      "x",
      { view: { kind: "folder", folderId: 3, tagIds: [] }, photo: null },
      { view: { kind: "home" }, photo: 1 },
    ])
      expect(loadPlace(state)).toBeNull();
  });
});

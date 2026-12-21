import { describe, expect, it } from "vitest";
import type { LibraryLists } from "../library/library.ts";
import { folder, mockLibrary } from "../testing/mockLibrary.ts";
import { search, searchIndex } from "./search.ts";

/** 기대값은 앱의 `ios/ChaenpicsTests/SearchTests.swift`와 같다. 같은 목데이터에서 같은 사진이 나와야 한다. */
function searcher(change?: (lists: LibraryLists) => void) {
  const index = searchIndex(mockLibrary(change));
  const find = (text: string, { scopeId = null, off = [] }: { scopeId?: string | null; off?: string[] } = {}) => {
    const result = search(index, { text, off: new Set(off), scopeId });
    return { ...result, ids: new Set(result.photoIds), titles: result.meanings.map((meaning) => meaning.title) };
  };
  return { find, library: index.library };
}

function addTag(lists: LibraryLists, name: string, kind: "person" | "pet" | "topic" | "occasion", id: string, photoIds: string[]) {
  lists.tags.push({ id, kind, name, status: "fixed" });
  lists.photoTags.push(...photoIds.map((photo_id) => ({ photo_id, tag_id: id })));
}

describe("이름 맞추기", () => {
  it("장소와 반려동물을 같이 썼을 때 칩이 둘이고 둘 다 맞는 사진만 나와야 한다", () => {
    const { find } = searcher();
    const result = find("애월 콩이");
    expect(result.titles).toEqual(["장소 · 애월", "반려동물 · 콩이"]);
    expect(result.ids).toEqual(new Set(["photo-32", "photo-34", "photo-35", "photo-40"]));
    expect(find("  콩이   애월 ").ids).toEqual(result.ids);
  });

  it("한글의 저장 방식과 대소문자가 달라도 같은 이름으로 찾아야 한다", () => {
    const { find } = searcher();
    const decomposed = "애월 콩이".normalize("NFD");
    expect(decomposed).not.toBe("애월 콩이");
    expect(find(decomposed).ids).toEqual(find("애월 콩이").ids);

    const films = find("PORTRA");
    expect(films.titles).toEqual(["필름 · Portra 400"]);
    expect(films.ids.size).toBeGreaterThan(0);
    expect(find("portra 400").ids).toEqual(films.ids);
  });

  it("번호로 나뉜 같은 이름과 더 긴 이름이 있을 때 서로 섞이지 않아야 한다", () => {
    const { find } = searcher((lists) => {
      addTag(lists, "이나무", "person", "a", ["photo-01"]);
      addTag(lists, "이나무(2)", "person", "b", ["photo-02"]);
      addTag(lists, "이나무 회사", "topic", "c", ["photo-03"]);
    });
    expect(find("이나무").photoIds).toEqual(["photo-01"]);
    expect(find("이나무(2)").photoIds).toEqual(["photo-02"]);
    expect(find("이나무 (2)").photoIds).toEqual(["photo-02"]);
    expect(find("이나무 회사").photoIds).toEqual(["photo-03"]);
  });

  it("한 낱말이 여러 뜻일 때 어느 쪽이든 맞으면 나오고 칩을 끄면 그 뜻만 빠져야 한다", () => {
    const { find, library } = searcher((lists) => addTag(lists, "애월", "topic", "tag-aewol", ["photo-01", "photo-55"]));
    const places = new Set(library.photos.filter((photo) => photo.place_name === "애월").map((photo) => photo.id));
    const both = find("애월");
    expect(both.titles).toEqual(["장소 · 애월", "태그 · 애월"]);
    expect([...places].every((id) => both.ids.has(id)) && both.ids.has("photo-55")).toBe(true);

    const [place, tag] = both.meanings.map((meaning) => meaning.id);
    expect(find("애월", { off: [tag ?? ""] }).ids).toEqual(places);
    // 모두 끈 낱말은 조건에서 빠진다.
    expect(find("애월 콩이", { off: [place ?? "", tag ?? ""] }).ids).toEqual(find("콩이").ids);
    expect(find("애월", { off: [place ?? "", tag ?? ""] }).hasFilters).toBe(false);
  });

  it("띄어 쓴 말이 통째로도 나눠서도 이름일 때 둘 다 찾고 칩으로 하나씩 끌 수 있어야 한다", () => {
    const split = searcher().find("애월 콩이");
    const { find } = searcher((lists) => {
      lists.folders.push(folder("애월 콩이", "folder-both"));
      const moved = lists.photos.find((photo) => photo.id === "photo-01");
      if (moved !== undefined) moved.folder_id = "folder-both";
    });
    const result = find("애월 콩이");
    expect(result.titles).toEqual(["폴더 · 애월 콩이", "장소 · 애월 + 반려동물 · 콩이"]);
    expect(result.ids).toEqual(new Set([...split.ids, "photo-01"]));

    const [whole, parts] = result.meanings.map((meaning) => meaning.id);
    expect(find("애월 콩이", { off: [whole ?? ""] }).ids).toEqual(split.ids);
    expect(find("애월 콩이", { off: [parts ?? ""] }).photoIds).toEqual(["photo-01"]);
    expect(find("엄마 애월 콩이").ids).toEqual(find("엄마 콩이 애월").ids);
  });

  it("나눈 말 중에 이름이 아닌 말이 있거나 함께 맞는 사진이 있을 수 없을 때 통째로만 봐야 한다", () => {
    const { find } = searcher((lists) => {
      addTag(lists, "콩이 생일날", "occasion", "tag-party", ["photo-01"]);
      lists.folders.push(
        folder("2026.10 부산", "folder-busan"),
        folder("2025.05 제주", "folder-old-jeju"),
        folder("애월 파리", "folder-places"),
      );
    });
    expect(find("콩이 생일날").titles).toEqual(["태그 · 콩이 생일날"]);
    expect(find("콩이 생일날").photoIds).toEqual(["photo-01"]);
    expect(find("2026.10 제주").titles).toEqual(["폴더 · 2026.10 제주"]);
    expect(find("애월 파리").titles).toEqual(["폴더 · 애월 파리"]);
    expect(find("portra 400").titles).toEqual(["필름 · Portra 400"]);
  });

  it("이름이 똑같은 폴더가 있어도 그 말이 들어간 폴더까지 함께 찾아야 한다", () => {
    const before = searcher().find("제주").ids;
    const { find } = searcher((lists) => lists.folders.push(folder("제주", "folder-plain")));
    expect(find("제주").ids).toEqual(before);
    expect(find("제주").titles).toEqual(["폴더 · 제주 2곳"]);
  });

  it("필름 이름이 똑같은 것과 한 낱말만 같은 것이 있으면 둘 다 찾아야 한다", () => {
    const { find } = searcher((lists) => {
      const film = lists.photos.find((photo) => photo.film_stock === "Portra 400");
      if (film !== undefined) lists.photos.push({ ...film, id: "photo-portra", film_stock: "Portra" });
    });
    expect(find("portra").titles).toEqual(["필름 · portra 2종"]);
    expect(find("portra").ids.has("photo-portra")).toBe(true);
  });

  it("괄호 번호 앞을 띄어 썼을 때도 그 번호의 이름만 찾아야 한다", () => {
    const { find } = searcher((lists) => {
      addTag(lists, "이나무", "person", "a", ["photo-01"]);
      addTag(lists, "이나무(2)", "person", "b", ["photo-02"]);
      lists.folders.push(folder("부산 (2)", "folder-busan"));
    });
    expect(find("이나무 (2)").titles).toEqual(["사람 · 이나무(2)"]);
    expect(find("부산(2)").titles).toEqual(["폴더 · 부산 (2)"]);
    expect(find("부산").titles).toEqual(["폴더 · 부산 (2)"]);
  });

  it("숨긴 사람은 이름을 다 쓰면 숨김 표시와 함께 사진이 나와야 한다", () => {
    const { find } = searcher((lists) => lists.hidden.push({ kind: "hidden_person", target_id: "tag-jimin" }));
    expect(find("지민").titles).toEqual(["사람 · 지민 · 숨김"]);
    expect(find("지민").photoIds).toHaveLength(2);
  });
});

describe("찾는 범위", () => {
  it("폴더 이름으로 찾거나 폴더 안에서 찾을 때 하위 폴더까지 나오고 다른 폴더의 사진은 없어야 한다", () => {
    const { find, library } = searcher();
    const jeju = new Set(["folder-jeju", "folder-jeju-day1", "folder-jeju-day2"]);
    const photos = new Set(library.photos.filter((photo) => jeju.has(photo.folder_id)).map((photo) => photo.id));
    expect(find("제주").titles).toEqual(["폴더 · 2026.10 제주"]);
    expect(find("제주").ids).toEqual(photos);

    const all = find("콩이").ids;
    const scoped = find("콩이", { scopeId: "folder-jeju" }).ids;
    expect(scoped).toEqual(new Set([...all].filter((id) => photos.has(id))));
    expect(scoped.size).toBeGreaterThan(0);
    expect(scoped.size).toBeLessThan(all.size);
  });

  it("같은 이름의 다른 폴더는 범위에 섞이지 않아야 한다", () => {
    const { find } = searcher((lists) => lists.folders.push(folder("1일차", "folder-other")));
    expect(find("1일차").titles).toEqual(["폴더 · 1일차 2곳"]);
  });
});

describe("메모", () => {
  it("이름이 아닌 말은 사진 메모에서 찾고 나머지 이름은 그 사진이 채워야 한다", () => {
    const { find } = searcher((lists) => {
      lists.memos = [{ id: "memo-new", target_kind: "photo", target_id: "photo-32", body: "신났다", updated_at: "2026-12-01T00:00:00Z" }];
    });
    const result = find("신났다 콩이");
    expect(result.photoIds).toEqual(["photo-32"]);
    expect(result.words.map((word) => word.meanings.length)).toEqual([0, 1]);
  });

  it("하루 메모에만 있는 말로는 사진이 나오지 않아야 한다(앱도 하루 메모는 메모 목록에만 보여준다)", () => {
    const { find } = searcher((lists) => {
      lists.memos = [{ id: "memo-day", target_kind: "day", target_id: "2026-10-02", body: "신났다", updated_at: "2026-12-01T00:00:00Z" }];
    });
    expect(find("신났다").photoIds).toEqual([]);
    expect(find("신났다").hasFilters).toBe(true);
  });
});

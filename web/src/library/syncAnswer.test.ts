import { describe, expect, it } from "vitest";
import type { Photo } from "../api/types.ts";
import { folder, mockLists } from "../testing/mockLibrary.ts";
import { applyChanges, hasChanges, readSyncAnswer, SyncAnswerError, type SyncChanges } from "./syncAnswer.ts";

const empty = (change: Partial<SyncChanges> = {}): SyncChanges => ({
  token: "t2",
  photos: [],
  removed_photo_ids: [],
  days: [],
  photo_tags: [],
  memos: [],
  links: [],
  tags: null,
  folders: null,
  dismissed_suggestions: null,
  ...change,
});

/** 목데이터에서 태그, 메모, 링크가 모두 붙은 사진. 넣는 규칙이 저절로 통과하지 않게 이런 사진으로 본다. */
function richPhoto() {
  const lists = mockLists();
  const photo = lists.photos.find(
    (p) =>
      lists.photoTags.some((row) => row.photo_id === p.id) &&
      lists.memos.some((memo) => memo.target_id === p.id) &&
      lists.links.some((link) => link.photo_id === p.id),
  );
  if (photo === undefined) throw new Error("목데이터에 태그, 메모, 링크가 모두 붙은 사진이 없어요");
  return { lists, photo };
}

describe("/sync 답 넣기", () => {
  it("바뀐 사진은 id마다 바꿔 끼우고 나머지 사진은 그대로 둬야 한다", () => {
    const { lists, photo } = richPhoto();
    const changed = { ...photo, favorite: !photo.favorite, deleted_at: null };

    const next = applyChanges(lists, empty({ photos: [changed] }));

    expect(next.photos).toHaveLength(lists.photos.length);
    expect(next.photos.find(({ id }) => id === photo.id)?.favorite).toBe(!photo.favorite);
    expect(next.photos.find(({ id }) => id === photo.id)).not.toHaveProperty("deleted_at");
  });

  it("휴지통에 간 사진과 완전히 지운 사진은 웹의 목록(휴지통 밖)에서 빼야 한다", () => {
    const lists = mockLists();
    const [trashed, purged] = lists.photos as [Photo, Photo];

    const next = applyChanges(
      lists,
      empty({ photos: [{ ...trashed, deleted_at: "2026-12-28T00:00:00Z" }], removed_photo_ids: [purged.id] }),
    );

    expect(next.photos.map(({ id }) => id)).not.toContain(trashed.id);
    expect(next.photos.map(({ id }) => id)).not.toContain(purged.id);
    expect(next.photos).toHaveLength(lists.photos.length - 2);
  });

  it("새 사진은 더해야 한다", () => {
    const lists = mockLists();
    const fresh = { ...(lists.photos[0] as Photo), id: "new-photo", deleted_at: null };

    expect(applyChanges(lists, empty({ photos: [fresh] })).photos.map(({ id }) => id)).toContain("new-photo");
  });

  it("답에 든 사진의 태그, 메모, 링크는 모두 지우고 답의 것으로 바꿔야 한다. 빈 목록이면 없어진 것이다", () => {
    const { lists, photo } = richPhoto();
    const keptTags = lists.photoTags.filter((row) => row.photo_id !== photo.id);

    const next = applyChanges(
      lists,
      empty({ photos: [{ ...photo, deleted_at: null }], photo_tags: [{ photo_id: photo.id, tag_id: "tag-new" }] }),
    );

    expect(next.photoTags.filter((row) => row.photo_id === photo.id)).toEqual([{ photo_id: photo.id, tag_id: "tag-new" }]);
    expect(next.photoTags.filter((row) => row.photo_id !== photo.id)).toEqual(keptTags);
    expect(next.memos.some((memo) => memo.target_id === photo.id)).toBe(false);
    expect(next.links.some((link) => link.photo_id === photo.id)).toBe(false);
  });

  it("휴지통에 간 사진의 태그, 메모, 링크는 남겨야 한다. 서버의 목록도 휴지통 사진의 것을 준다", () => {
    const { lists, photo } = richPhoto();
    const tags = lists.photoTags.filter((row) => row.photo_id === photo.id);

    const next = applyChanges(lists, empty({ photos: [{ ...photo, deleted_at: "2026-12-28T00:00:00Z" }], photo_tags: tags }));

    expect(next.photoTags.filter((row) => row.photo_id === photo.id)).toEqual(tags);
  });

  it("하루 메모는 `days`의 하루에 딸린 것만 바꿔야 한다", () => {
    const lists = mockLists();
    lists.memos.push(
      { id: "day-a", target_kind: "day", target_id: "2026-10-02", body: "옛 글", updated_at: "2026-10-02T00:00:00Z" },
      { id: "day-b", target_kind: "day", target_id: "2026-10-03", body: "그대로", updated_at: "2026-10-03T00:00:00Z" },
    );
    const rewritten = {
      id: "day-a",
      target_kind: "day" as const,
      target_id: "2026-10-02",
      body: "새 글",
      updated_at: "2026-12-28T00:00:00Z",
    };

    const next = applyChanges(lists, empty({ days: ["2026-10-02"], memos: [rewritten] }));

    expect(next.memos.filter((memo) => memo.target_kind === "day")).toEqual([
      { id: "day-b", target_kind: "day", target_id: "2026-10-03", body: "그대로", updated_at: "2026-10-03T00:00:00Z" },
      rewritten,
    ]);
  });

  it("태그, 폴더, 숨김은 null이면 그대로, 목록이면 통째로 바꿔야 한다", () => {
    const lists = mockLists();
    const kept = applyChanges(lists, empty());
    expect(kept.folders).toBe(lists.folders);
    expect(kept.tags).toBe(lists.tags);
    expect(kept.hidden).toBe(lists.hidden);

    const next = applyChanges(
      lists,
      empty({
        folders: [folder("새 폴더", "f-new")],
        tags: [],
        dismissed_suggestions: [
          { kind: "hidden_person", target_id: "tag-1" },
          { kind: "duplicate", target_id: "photo-1" },
        ],
      }),
    );
    expect(next.folders.map(({ id }) => id)).toEqual(["f-new"]);
    expect(next.tags).toEqual([]);
    // `GET /cleanup/dismissed`의 것은 웹의 숨김 목록(`GET /people/hidden`)에 없다.
    expect(next.hidden).toEqual([{ kind: "hidden_person", target_id: "tag-1" }]);
  });

  it("받은 목록은 고치지 않아야 한다", () => {
    const lists = mockLists();
    const before = JSON.stringify(lists);

    applyChanges(lists, empty({ removed_photo_ids: [(lists.photos[0] as Photo).id], folders: [] }));

    expect(JSON.stringify(lists)).toBe(before);
  });

  it("바뀐 것이 없는 답을 가려야 한다", () => {
    expect(hasChanges(empty())).toBe(false);
    expect(hasChanges(empty({ days: ["2026-10-02"] }))).toBe(true);
    expect(hasChanges(empty({ tags: [] }))).toBe(true);
  });
});

describe("/sync 답 읽기", () => {
  const body = { ...empty(), faces: [], similar: null };

  it("서버의 답을 그대로 읽어야 한다", () => {
    expect(readSyncAnswer(body)).toEqual(empty());
  });

  it("full_required는 이유와 토큰만 읽어야 한다", () => {
    expect(readSyncAnswer({ full_required: "too_many_changes", token: "t3" })).toEqual({ full_required: "too_many_changes", token: "t3" });
  });

  it.each([
    ["토큰이 없음", { ...body, token: undefined }],
    ["사진이 목록이 아님", { ...body, photos: null }],
    ["사진에 id가 없음", { ...body, photos: [{ folder_id: "f", sha256: "x" }] }],
    ["지운 사진 id가 글자가 아님", { ...body, removed_photo_ids: [1] }],
    ["태그가 목록도 null도 아님", { ...body, tags: {} }],
    ["답이 객체가 아님", "ok"],
  ])("모양이 틀린 답(%s)은 넣지 않고 던져야 한다", (_, answer) => {
    expect(() => readSyncAnswer(answer)).toThrow(SyncAnswerError);
  });
});

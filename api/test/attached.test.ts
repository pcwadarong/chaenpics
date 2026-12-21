import { describe, expect, it } from "vitest";
import { library } from "../seed/library.ts";
import { changeAttached } from "../src/changes.ts";
import app from "../src/index.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
const { request } = server;

const rows = async (path: string): Promise<Json[]> => (await server.readAll(path)).pages.flat();
const memo = async (id: string) => (await rows("/memos")).find((row) => row.id === id);
const link = async (id: string) => (await rows("/links")).find((row) => row.id === id);
const tagsOf = async (photoId: string) =>
  (await rows("/photo-tags")).filter(({ photo_id }) => photo_id === photoId).map(({ tag_id }) => tag_id as string).sort();
const undo = (changeId: string, confirmed_count?: number) => request("POST", `/changes/${changeId}/undo`, { confirmed_count });
const editTags = (photo_ids: string[], edits: Json, confirmed_count: number | undefined = photo_ids.length) =>
  request("PATCH", "/photo-tags", { photo_ids, ...edits, confirmed_count });
const sql = async (text: string) => (await server.env()).DB.prepare(text).run();
const recordCount = async () => (await server.env()).DB.prepare("SELECT count(*) AS n FROM photo_changes").first("n");

const UTC_SECONDS = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/;
const TRICKY = "첫 줄\n\"따옴표\" \\ 'x' 🐶\u0007\u2028끝 ";

describe("메모", () => {
  it("사진에 추가했을 때, 그 사진의 메모 전부가 응답으로 오고 목록에도 있어야 한다", async () => {
    const { status, body } = await request("POST", "/memos", { photo_id: "photo-40", body: TRICKY });

    expect([status, body.changed_count]).toEqual([200, 1]);
    expect(body.memos).toEqual([
      expect.objectContaining({ id: "memo-1" }),
      { id: expect.any(String), target_kind: "photo", target_id: "photo-40", body: TRICKY, updated_at: expect.stringMatching(UTC_SECONDS) },
    ]);
    expect(await memo(body.memos[1].id)).toEqual(body.memos[1]);
  });

  it("고쳤을 때, 그 메모의 글과 시각만 바뀌고 되돌리면 시각까지 원래대로여야 한다", async () => {
    const before = await rows("/memos");
    const { body } = await request("PATCH", "/memos/memo-1", { body: TRICKY });
    expect(await rows("/memos")).toEqual(
      before.map((row) => (row.id === "memo-1" ? { ...row, body: TRICKY, updated_at: expect.stringMatching(UTC_SECONDS) } : row)),
    );
    expect((await memo("memo-1"))!.updated_at).not.toBe(before.find(({ id }) => id === "memo-1")!.updated_at);

    const undone = await undo(body.change_id);
    expect(undone.body.memos).toEqual([before.find(({ id }) => id === "memo-1")]);
    expect(undone.body.photos).toHaveLength(1);
    expect(await rows("/memos")).toEqual(before);
  });

  it("지웠을 때, 목록에서 빠지고 되돌리면 같은 메모가 돌아와야 한다", async () => {
    await request("PATCH", "/memos/memo-1", { body: TRICKY });
    const before = await memo("memo-1");
    const { status, body } = await request("POST", "/memos/memo-1/remove", {});
    expect([status, body.memos]).toEqual([200, []]);
    expect(await memo("memo-1")).toBeUndefined();

    expect((await undo(body.change_id)).status).toBe(200);
    expect(await memo("memo-1")).toEqual(before);
  });

  it("추가한 뒤 고쳤을 때, 추가를 되돌리면 고친 글이 사라지지 않게 거절해야 한다", async () => {
    const added = (await request("POST", "/memos", { photo_id: "photo-01", body: "처음" })).body;
    const { id } = added.memos[0];
    await request("PATCH", `/memos/${id}`, { body: "고침" });

    expect(await undo(added.change_id)).toEqual({ status: 409, body: { error: "changed_later", photo_ids: ["photo-01"] } });
    expect((await memo(id))!.body).toBe("고침");
  });

  it("비었거나 너무 길거나 저장할 수 없는 글자가 있을 때, 저장하지 않고 이유를 알려야 한다", async () => {
    const add = (body: string) => request("POST", "/memos", { photo_id: "photo-01", body });
    expect(await add(" \n ")).toEqual({ status: 400, body: { error: "memo_empty" } });
    expect(await add("가".repeat(20_001))).toEqual({ status: 400, body: { error: "memo_too_long", max_length: 20_000 } });
    expect((await add("a\ud800")).status).toBe(400);
    expect((await add("a\0b")).status).toBe(400);
    expect(await recordCount()).toBe(0);
    expect((await add("가".repeat(20_000))).status).toBe(200);
  });

  it("없는 메모일 때, 404로 알리고 기록을 남기지 않아야 한다", async () => {
    const notFound = { status: 404, body: { error: "memo_not_found", memo_id: "memo-none" } };
    expect(await request("PATCH", "/memos/memo-none", { body: "x" })).toEqual(notFound);
    expect(await request("POST", "/memos/memo-none/remove", {})).toEqual(notFound);
    expect(await recordCount()).toBe(0);
  });

  it("고치기 직전에 다른 요청이 지웠을 때, 지운 메모가 되살아나지 않아야 한다", async () => {
    const { DB } = await server.env();
    const db = {
      prepare: (text: string) => DB.prepare(text),
      batch: async (statements: D1PreparedStatement[]) => {
        await request("POST", "/memos/memo-1/remove", {});
        return DB.batch(statements);
      },
    } as D1Database;
    const after = { "memo-1": { body: "늦은 수정", updated_at: "2026-12-20T00:00:00Z" } };
    const result = await changeAttached(db, "memos", { photoIds: ["photo-40"], after, existingOnly: true });

    expect(result).toEqual({ change_id: null, changed_count: 0, memos: [] });
    expect(await memo("memo-1")).toBeUndefined();
  });

  it("본문 형식이 application/json이 아닐 때, 지우지 않고 415로 거절해야 한다", async () => {
    for (const path of ["/memos/memo-1/remove", "/links/link-1/remove"]) {
      const response = await server.fetch(path, { method: "POST", headers: { "content-type": "text/plain" }, body: "{}" });
      expect(response.status).toBe(415);
    }
    expect(await recordCount()).toBe(0);
  });
});

describe("링크", () => {
  it("추가하고 이름만 고치고 지웠을 때, 하나씩 되돌리면 처음으로 돌아가야 한다", async () => {
    const before = await rows("/links");
    const added = await request("POST", "/links", {
      photo_id: "photo-01",
      url: "https://stockroll.example/rolls/08?a=1#b",
      label: "롤 #08 기록",
      app: "stockroll",
    });
    const [created] = added.body.links;
    expect(created).toEqual({
      ...{ id: expect.any(String), photo_id: "photo-01", url: "https://stockroll.example/rolls/08?a=1#b" },
      ...{ label: "롤 #08 기록", app: "stockroll" },
    });
    const edited = await request("PATCH", `/links/${created.id}`, { label: null });
    expect(edited.body.links).toEqual([{ ...created, label: null }]);
    const removed = await request("POST", `/links/${created.id}/remove`, {});
    expect(removed.body.links).toEqual([]);

    expect((await undo(removed.body.change_id)).body.links).toEqual([{ ...created, label: null }]);
    expect((await undo(edited.body.change_id)).body.links).toEqual([created]);
    expect((await undo(added.body.change_id)).body.links).toEqual([]);
    expect(await rows("/links")).toEqual(before);
  });

  it("이름을 고치는 요청이 쓰이기 직전에 주소가 바뀌었을 때, 바뀐 주소가 남아야 한다", async () => {
    const { DB } = await server.env();
    const db = {
      prepare: (text: string) => DB.prepare(text),
      batch: async (statements: D1PreparedStatement[]) => {
        await request("PATCH", "/links/link-1", { url: "https://new.example/" });
        return DB.batch(statements);
      },
    } as D1Database;
    await changeAttached(db, "links", { photoIds: ["photo-40"], after: { "link-1": { label: "새 이름" } }, existingOnly: true });

    expect(await link("link-1")).toMatchObject({ url: "https://new.example/", label: "새 이름", app: "stockroll" });
  });

  it.each([
    ...["javascript:alert(1)", "java\nscript:alert(1)", " JavaScript:alert(1)", "data:text/html,x", "file:///etc/passwd", "tel:01012345678"],
    ...["stockroll://rolls/07", "https://user:pw@example.com", "https://bank.example@evil.example", "//example.com", "example.com", "", "https://"],
    `https://example.com/${"a".repeat(2_048)}`,
  ])("주소가 %j일 때, 추가도 수정도 하지 않고 알려야 한다", async (url) => {
    const rejected = { status: 400, body: { error: "link_url_invalid" } };
    expect(await request("POST", "/links", { photo_id: "photo-01", url, label: null, app: null })).toEqual(rejected);
    expect(await request("PATCH", "/links/link-1", { url })).toEqual(rejected);
    expect(await recordCount()).toBe(0);
  });

  it.each([
    [" HTTPS://Blog.Example/제주 2편 ", "https://blog.example/%EC%A0%9C%EC%A3%BC%202%ED%8E%B8"],
    ["http://[::1]:80/a[가]|b?q[]=%EA%B0%80&p=100%#c#d", "http://[::1]/a%5B%EA%B0%80%5D%7Cb?q%5B%5D=%EA%B0%80&p=100%25#c%23d"],
  ])("주소가 %j일 때, 검사하고 iOS가 그대로 읽는 모양으로 저장해야 한다", async (url, stored) => {
    const { body } = await request("PATCH", "/links/link-1", { url });
    expect(body.links.find(({ id }: Json) => id === "link-1").url).toBe(stored);
  });

  it("없는 링크이거나 바꿀 값이 없거나 이름이 비었을 때, 바꾸지 않고 거절해야 한다", async () => {
    const notFound = { status: 404, body: { error: "link_not_found", link_id: "none" } };
    expect(await request("PATCH", "/links/none", { label: "x" })).toEqual(notFound);
    expect(await request("POST", "/links/none/remove", {})).toEqual(notFound);
    expect((await request("PATCH", "/links/link-1", {})).status).toBe(400);
    expect((await request("PATCH", "/links/link-1", { label: " " })).status).toBe(400);
  });
});

describe("POST /tags", () => {
  const create = (name: string, kind = "topic") => request("POST", "/tags", { kind, name });

  it("새 이름일 때, 앞뒤 공백을 빼고 NFC로 맞춘 임시 태그가 생겨야 한다", async () => {
    const { status, body } = await create(" 바닷가 ".normalize("NFD"), "mood");
    expect([status, body]).toEqual([
      201,
      { id: expect.any(String), kind: "mood", name: "바닷가", status: "temporary", created_at: expect.any(String) },
    ]);
    expect(await rows("/tags")).toContainEqual(body);
  });

  it("종류가 달라도 같은 이름이 있을 때, 만들지 않고 있는 태그를 알려야 한다", async () => {
    for (const name of ["바다", " 바다\n", "바다".normalize("NFD")]) {
      expect(await create(name, "mood")).toEqual({
        status: 409,
        body: { error: "tag_name_taken", tag: { id: "tag-sea", kind: "topic", name: "바다", status: "fixed", created_at: null } },
      });
    }
    expect(await rows("/tags")).toHaveLength(library.tags!.length);
  });

  it("같은 이름을 동시에 만들었을 때, 하나만 생겨야 한다", async () => {
    const results = await Promise.all(Array.from({ length: 5 }, () => create("공연", "occasion")));
    expect(results.map(({ status }) => status).sort()).toEqual([201, 409, 409, 409, 409]);
    expect((await rows("/tags")).filter(({ name }) => name === "공연")).toHaveLength(1);
  });

  it("사람의 이름과 같을 때는 만들고, 사람과 반려동물은 여기서 만들지 않아야 한다", async () => {
    expect((await create("지민")).status).toBe(201);
    expect((await create("새 사람", "person")).status).toBe(400);
    expect((await create("새 강아지", "pet")).status).toBe(400);
    expect((await request("POST", "/tags", { kind: "topic", name: "산", status: "fixed" })).status).toBe(400);
  });

  it("이름이 비었거나 100자를 넘을 때, 폴더 이름처럼 이유를 알려야 한다", async () => {
    expect(await create("\u3000")).toEqual({ status: 400, body: { error: "tag_name_empty" } });
    expect(await create("가".repeat(101))).toEqual({ status: 400, body: { error: "tag_name_too_long", max_length: 100 } });
  });
});

describe("PATCH /photo-tags", () => {
  const ids = ["photo-01", "photo-02", "photo-03"];

  it("여러 장에 붙이고 뗐을 때, 실제로 바뀐 장 수만 세고 한 번에 되돌리면 원래 있던 태그는 남아야 한다", async () => {
    await editTags(["photo-01"], { add_tag_ids: ["tag-sea"] });
    await editTags(["photo-02"], { add_tag_ids: ["tag-sky"] });
    const before = await Promise.all(ids.map(tagsOf));
    const { body } = await editTags(ids, { add_tag_ids: ["tag-sea", "tag-best"], remove_tag_ids: ["tag-sky"] });
    const after = await Promise.all(ids.map(tagsOf));

    expect(body.changed_count).toBe(3);
    for (const tags of after) expect(tags).toEqual(expect.arrayContaining(["tag-best", "tag-sea"]));
    expect(after.flat()).not.toContain("tag-sky");
    expect(body.photo_tags).toHaveLength(after.flat().length);

    const undone = await undo(body.change_id, 3);
    expect(undone.body.photo_tags).toHaveLength(before.flat().length);
    expect(undone.body).not.toHaveProperty("memos");
    expect(await Promise.all(ids.map(tagsOf))).toEqual(before);
  });

  it("이미 붙어 있는 사진이 섞였을 때, 그 사진은 기록하지 않고 나중에 떼어도 나머지를 되돌릴 수 있어야 한다", async () => {
    await editTags(["photo-01"], { add_tag_ids: ["tag-best"] });
    const { body } = await editTags(ids, { add_tag_ids: ["tag-best"] });
    expect(body.changed_count).toBe(2);
    await editTags(["photo-01"], { remove_tag_ids: ["tag-best"] });

    expect((await undo(body.change_id, 2)).status).toBe(200);
    expect((await Promise.all(ids.map(tagsOf))).flat()).not.toContain("tag-best");
    expect((await editTags(["photo-01"], { remove_tag_ids: ["tag-best"] })).body).toMatchObject({ change_id: null, changed_count: 0 });
  });

  it("붙인 태그를 나중에 뗐을 때, 붙이기를 되돌리지 않고 어떤 사진인지 알려야 한다", async () => {
    const { body } = await editTags(ids, { add_tag_ids: ["tag-best"] });
    await editTags(["photo-02"], { remove_tag_ids: ["tag-best"] });

    expect(await undo(body.change_id, 3)).toEqual({ status: 409, body: { error: "changed_later", photo_ids: ["photo-02"] } });
    expect(await tagsOf("photo-01")).toContain("tag-best");
  });

  it("그 뒤에 다른 태그나 폴더만 바꿨을 때, 되돌려도 나중 변경은 남아야 한다", async () => {
    const { body } = await editTags(["photo-01"], { add_tag_ids: ["tag-best"] });
    await editTags(["photo-01"], { add_tag_ids: ["tag-retake"] });
    await request("PATCH", "/photos", { photos: [{ id: "photo-01", set: { folder_id: "folder-keep" } }] });

    expect((await undo(body.change_id)).status).toBe(200);
    expect(await tagsOf("photo-01")).toContain("tag-retake");
    expect(await tagsOf("photo-01")).not.toContain("tag-best");
    expect((await request("GET", "/photos/photo-01")).body.folder_id).toBe("folder-keep");
  });

  it.each([1, 4])("세 장인데 확인한 장 수가 %s일 때, 붙이기도 되돌리기도 하지 않고 실제 장 수를 알려야 한다", async (count) => {
    const rejected = { status: 409, body: { error: "confirmation_required", target_count: 3 } };
    expect(await editTags(ids, { add_tag_ids: ["tag-best"] }, count)).toEqual(rejected);
    expect(await recordCount()).toBe(0);

    const { body } = await editTags(ids, { add_tag_ids: ["tag-best"] });
    expect(await undo(body.change_id, count)).toEqual(rejected);
    expect(await tagsOf("photo-03")).toContain("tag-best");
  });

  it("없는 사진이나 태그가 섞였을 때, 아무것도 바꾸지 않고 무엇이 없는지 알려야 한다", async () => {
    expect(await editTags(["photo-01", "none"], { add_tag_ids: ["tag-best"] })).toEqual({
      status: 404,
      body: { error: "photo_not_found", photo_ids: ["none"] },
    });
    expect(await editTags(["photo-01"], { add_tag_ids: ["tag-best", "none"] })).toEqual({
      status: 404,
      body: { error: "tag_not_found", tag_ids: ["none"] },
    });
    expect(await recordCount()).toBe(0);
  });

  it.each([
    ["태그가 없음", {}],
    ["같은 태그를 붙이면서 뗌", { add_tag_ids: ["tag-sea"], remove_tag_ids: ["tag-sea"] }],
    ["21개", { add_tag_ids: Array.from({ length: 21 }, (_, i) => `t${i}`) }],
  ])("태그 목록이 잘못됐을 때(%s), 400으로 거절해야 한다", async (_, edits) => {
    expect((await editTags(["photo-01"], edits)).status).toBe(400);
  });

  it("한도인 5,000장에 태그 20개를 붙이고 되돌렸을 때, D1의 제한에 걸리지 않아야 한다", async () => {
    await sql(`WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 5000)
      INSERT INTO photos (id, folder_id, sha256, r2_key, thumb_sm_key, thumb_lg_key, mime, bytes, width, height, kind,
        favorite, taken_at_original, tz_offset, source, file_name, imported_at)
      SELECT 'bulk-' || i, 'folder-keep', 'b' || i, 'b' || i, '', '', mime, bytes, width, height, kind, favorite,
        taken_at_original, tz_offset, source, file_name, imported_at FROM n, photos p WHERE p.id = 'photo-01'`);
    await sql(`WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 20)
      INSERT INTO tags (id, kind, name, status) SELECT 'bulk-tag-' || i, 'topic', '태그 ' || i, 'temporary' FROM n`);
    const bulk = Array.from({ length: 5_000 }, (_, i) => `bulk-${i + 1}`);
    const add_tag_ids = Array.from({ length: 20 }, (_, i) => `bulk-tag-${i + 1}`);

    const { status, body } = await editTags(bulk, { add_tag_ids });
    expect([status, body.changed_count, body.photo_tags.length]).toEqual([200, 5_000, 100_000]);
    const undone = await undo(body.change_id, 5_000);
    expect([undone.status, undone.body.photo_tags]).toEqual([200, []]);
  });
});

describe("휴지통에 있거나 지우는 중인 사진", () => {
  const changes = (): [string, string, Json][] => [
    ["POST", "/memos", { photo_id: "photo-40", body: "새 메모" }],
    ["PATCH", "/memos/memo-1", { body: "고친 메모" }],
    ["POST", "/memos/memo-1/remove", {}],
    ["POST", "/links", { photo_id: "photo-40", url: "https://a.example", label: null, app: null }],
    ["PATCH", "/links/link-1", { label: "고친 이름" }],
    ["POST", "/links/link-1/remove", {}],
    ["PATCH", "/photo-tags", { photo_ids: ["photo-40"], add_tag_ids: ["tag-best"] }],
  ];

  it("휴지통에 있을 때, 사진 수정처럼 바꿀 수 있어야 한다", async () => {
    await request("POST", "/photos/trash", { photo_ids: ["photo-40"] });
    for (const [method, path, body] of changes()) {
      const result = await request(method, path, body);
      expect([result.status, result.body.changed_count], `${method} ${path}`).toEqual([200, 1]);
    }
  });

  it("지우는 중일 때, 바꾸기와 되돌리기 모두 photo_purging으로 거절하고 아무것도 바꾸지 않아야 한다", async () => {
    const { body } = await editTags(["photo-40"], { add_tag_ids: ["tag-best"] });
    await sql("UPDATE photos SET deleted_at = '2026-12-01T00:00:00Z', purge_run_id = 'run' WHERE id = 'photo-40'");
    const read = async () => [await rows("/memos"), await rows("/links"), await rows("/photo-tags"), await recordCount()];
    const before = await read();
    const purging = { status: 409, body: { error: "photo_purging", photo_ids: ["photo-40"] } };

    for (const [method, path, change] of changes()) expect(await request(method, path, change), `${method} ${path}`).toEqual(purging);
    expect(await editTags(["photo-01", "photo-40"], { add_tag_ids: ["tag-best"] })).toEqual(purging);
    expect(await undo(body.change_id)).toEqual(purging);
    expect(await read()).toEqual(before);
  });
});

describe("revision", () => {
  const revision = async () => (await request("GET", "/memos")).body.revision;

  it("메모, 링크, 태그를 바꾸거나 되돌릴 때마다, revision이 달라져야 한다", async () => {
    const changes: [string, string, Json][] = [
      ["POST", "/memos", { photo_id: "photo-01", body: "새 메모" }],
      ["PATCH", "/memos/memo-1", { body: "고친 메모" }],
      ["POST", "/memos/memo-2/remove", {}],
      ["POST", "/links", { photo_id: "photo-01", url: "https://a.example", label: null, app: null }],
      ["PATCH", "/links/link-1", { label: "고친 이름" }],
      ["POST", "/links/link-3/remove", {}],
      ["PATCH", "/photo-tags", { photo_ids: ["photo-01"], add_tag_ids: ["tag-best"] }],
      ["PATCH", "/photo-tags", { photo_ids: ["photo-01"], remove_tag_ids: ["tag-best"] }],
    ];
    const seen = [await revision()];
    for (const [method, path, body] of changes) {
      const { change_id } = (await request(method, path, body)).body;
      seen.push(await revision());
      if (path === "/photo-tags") continue;
      expect((await undo(change_id)).status, path).toBe(200);
      seen.push(await revision());
    }
    expect(new Set(seen).size).toBe(seen.length);
  });

  it("새 태그를 만들거나 비우기 상태만 바뀌었을 때, revision은 그대로여야 한다", async () => {
    await request("POST", "/photos/trash", { photo_ids: ["photo-01"] });
    const before = await revision();
    await request("POST", "/tags", { kind: "topic", name: "산" });
    await sql("UPDATE photos SET purge_requested_at = '2026-12-20T00:00:00Z', purge_run_id = 'run' WHERE id = 'photo-01'");

    expect(await revision()).toBe(before);
  });
});

describe("확인한 뒤 쓰기 전에 사진이 완전히 지워졌을 때", () => {
  /** 휴지통 비우기가 한 장을 지운 것과 같다. 딸린 행부터 지워야 외래 키에 걸리지 않는다. */
  const ERASE = [
    "DELETE FROM memos WHERE target_kind = 'photo' AND target_id = ?1",
    "DELETE FROM links WHERE photo_id = ?1",
    "DELETE FROM photo_tags WHERE photo_id = ?1",
    "DELETE FROM faces WHERE photo_id = ?1",
    "DELETE FROM similar_members WHERE photo_id = ?1 OR group_id IN (SELECT id FROM similar_groups WHERE cover_photo_id = ?1)",
    "DELETE FROM similar_groups WHERE cover_photo_id = ?1",
    "UPDATE folders SET cover_photo_id = NULL WHERE cover_photo_id = ?1",
    "DELETE FROM photos WHERE id = ?1",
  ];
  const erasingFirst = (DB: D1Database, photoId: string) =>
    ({
      prepare: (text: string) => DB.prepare(text),
      batch: async (statements: D1PreparedStatement[]) => {
        await DB.batch(ERASE.map((text) => DB.prepare(text).bind(photoId)));
        return DB.batch(statements);
      },
    }) as D1Database;

  const changes = [
    ["메모 추가", "memos", ["photo-40"], { "memo-new": { body: "늦은 메모", updated_at: "2026-12-20T00:00:00Z" } }],
    ["링크 추가", "links", ["photo-40"], { "link-new": { url: "https://a.example", label: null, app: null } }],
    ["태그 붙이기", "photo_tags", ["photo-01", "photo-40"], { "tag-best": {} }],
  ] as const;
  const cases = changes.flatMap(([name, ...change]) => [
    [name, "change_id 없이", ...change] as const,
    [name, "change_id와 함께", ...change] as const,
  ]);

  it.each(cases)("%s를 %s 보내면, 404 photo_not_found를 주고 아무것도 남기지 않아야 한다", async (_, withId, table, photoIds, after) => {
    const { DB } = await server.env();
    const request = withId === "change_id와 함께" ? { id: crypto.randomUUID(), fingerprint: "요청" } : undefined;
    const change = changeAttached(erasingFirst(DB, "photo-40"), table, {
      photoIds: [...photoIds],
      after,
      confirmedCount: photoIds.length,
      request,
    });

    await expect(change).rejects.toMatchObject({ status: 404, code: "photo_not_found", detail: { photo_ids: ["photo-40"] } });
    expect(await recordCount()).toBe(0);
    expect(await tagsOf("photo-01")).not.toContain("tag-best");
  });

  it.each([
    ["PATCH", "/memos/memo-1", { body: "늦은 수정" }, { error: "memo_not_found", memo_id: "memo-1" }],
    ["POST", "/memos/memo-1/remove", {}, { error: "memo_not_found", memo_id: "memo-1" }],
    ["PATCH", "/links/link-1", { label: "늦은 이름" }, { error: "link_not_found", link_id: "link-1" }],
    ["POST", "/links/link-1/remove", {}, { error: "link_not_found", link_id: "link-1" }],
  ])("%s %s는, 그 메모나 링크가 없다는 404를 주고 아무것도 남기지 않아야 한다", async (method, path, body, error) => {
    const env = await server.env();
    const response = await app.fetch(
      new Request(`http://localhost${path}`, { method, headers: { "content-type": "application/json" }, body: JSON.stringify(body) }),
      { ...env, DB: erasingFirst(env.DB, "photo-40") },
    );

    expect([response.status, await response.json()]).toEqual([404, error]);
    expect(await recordCount()).toBe(0);
  });
});

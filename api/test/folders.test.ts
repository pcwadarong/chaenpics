import { createHash } from "node:crypto";
import { describe, expect, it } from "vitest";
import { changePhotos } from "../src/changes.ts";
import { library } from "../seed/library.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();

const folders = async (): Promise<Json[]> => (await server.request("GET", "/folders")).body.items;
const create = (name: string, parent_id: string | null = null) => server.request("POST", "/folders", { name, parent_id });

describe("GET /folders/inbox", () => {
  it("받은 편지함의 이름이 바뀌었을 때도, 같은 폴더의 id를 주어야 한다", async () => {
    const { DB } = await server.env();
    await DB.prepare("UPDATE folders SET name = '새 사진' WHERE id = 'folder-inbox'").run();

    expect(await server.request("GET", "/folders/inbox")).toEqual({ status: 200, body: { id: "folder-inbox" } });
  });
});

describe("POST /folders", () => {
  it("폴더를 만들었을 때, 같은 위치의 맨 뒤에 생기고 부모의 시각은 그대로여야 한다", async () => {
    const before = await folders();
    const root = await create("오사카");
    const child = await create("3일차", "folder-jeju");
    const empty = await create("1일차", root.body.id);

    expect(root).toStrictEqual({
      status: 201,
      body: {
        id: expect.any(String),
        parent_id: null,
        name: "오사카",
        sort_order: 5,
        cover_photo_id: null,
        offline_pinned: false,
        updated_at: expect.stringMatching(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/),
      },
    });
    expect([child.body.sort_order, empty.body.sort_order]).toEqual([2, 0]);
    const created = [root, child, empty].map(({ body }) => body);
    const after = await folders();
    expect(after).toHaveLength(11);
    expect(after).toEqual(expect.arrayContaining([...before, ...created]));
  });

  it.each([
    ["맨 위 폴더", "간직", null],
    ["하위 폴더", "1일차", "folder-jeju"],
    ["앞뒤 공백", " \n간직\u3000", null],
    ["앞뒤의 폭 없는 공백", "\u200b간직\u0085", null],
    ["자모가 풀린 한글", "간직".normalize("NFD"), null],
  ])("%s의 이름이 겹칠 때, 만들지 않고 앱이 구분할 수 있는 409를 주어야 한다", async (_, name, parentId) => {
    expect(await create(name, parentId)).toEqual({ status: 409, body: { error: "folder_name_taken" } });
    expect(await folders()).toHaveLength(library.folders!.length);
  });

  it("위치나 대소문자가 다를 때, 비슷한 이름도 만들 수 있어야 한다", async () => {
    for (const [name, parentId] of [["1일차", null], ["trip", null], ["Trip", null], ["간직", "folder-travel"]] as const) {
      expect((await create(name, parentId)).status, name).toBe(201);
    }
  });

  it("자모가 풀린 한글과 앞뒤 공백을 보냈을 때, 맞춘 이름으로 저장해야 한다", async () => {
    expect((await create(` ${"부산 여행".normalize("NFD")} `)).body.name).toBe("부산 여행");
  });

  it("이름이 비었거나 부모가 없을 때, 무엇이 문제인지 알려야 한다", async () => {
    expect(await create(" \t\u200b")).toEqual({ status: 400, body: { error: "folder_name_empty" } });
    expect(await create("새 폴더", "folder-none")).toEqual({
      status: 404,
      body: { error: "folder_not_found", folder_ids: ["folder-none"] },
    });
  });

  it("이름이 100자일 때까지만, 코드 포인트로 세어 만들 수 있어야 한다", async () => {
    const tooLong = { status: 400, body: { error: "folder_name_too_long", max_length: 100 } };

    expect((await create(` ${"각".repeat(100).normalize("NFD")} `)).body.name).toBe("각".repeat(100));
    expect((await create("🐶".repeat(100))).status).toBe(201);
    expect(await create("가".repeat(101))).toEqual(tooLong);
    expect(await create("🐶".repeat(101))).toEqual(tooLong);
  });

  it("가운데 공백이 아주 길 때, 서버가 멈추지 않고 바로 거절해야 한다", async () => {
    const startedAt = performance.now();
    const { status, body } = await create(`a${" ".repeat(300_000)}b`);

    expect([status, body.error]).toEqual([400, "folder_name_too_long"]);
    expect(performance.now() - startedAt).toBeLessThan(1_000);
  });

  it.each([null, "folder-travel"])("부모가 %s인 같은 폴더를 동시에 만들었을 때, 하나만 생겨야 한다", async (parentId) => {
    const responses = await Promise.all(Array.from({ length: 5 }, () => create("오사카", parentId)));

    expect(responses.map(({ status }) => status).sort()).toEqual([201, 409, 409, 409, 409]);
    expect((await folders()).filter(({ name }) => name === "오사카")).toHaveLength(1);
  });
});

describe("folders.updated_at", () => {
  const OLD = "2020-01-01T00:00:00Z";
  const resetTimes = async () => (await server.env()).DB.prepare("UPDATE folders SET updated_at = ?").bind(OLD).run();
  /** 그동안 시각이 바뀐 폴더. */
  const touched = async () =>
    (await folders()).filter(({ updated_at }) => updated_at !== OLD).map(({ id }) => id).sort();
  const move = (id: string, folder_id: string) =>
    server.request("PATCH", "/photos", { photos: [{ id, set: { folder_id } }] });
  const trash = (id: string) => server.request("POST", "/photos/trash", { photo_ids: [id] });
  const restore = (id: string) => server.request("POST", "/photos/restore", { photo_ids: [id] });

  it("사진을 옮기고 되돌렸을 때, 두 폴더의 시각만 바뀌고 부모는 그대로여야 한다", async () => {
    await resetTimes();
    const { body } = await move("photo-01", "folder-jeju-day1");
    expect(await touched()).toEqual(["folder-inbox", "folder-jeju-day1"]);

    await resetTimes();
    await server.request("POST", `/changes/${body.change_id}/undo`, {});
    expect(await touched()).toEqual(["folder-inbox", "folder-jeju-day1"]);
  });

  it("휴지통에 넣고, 복구하고, 각각 되돌렸을 때, 그때마다 사진이 있던 폴더의 시각만 바뀌어야 한다", async () => {
    for (const action of [trash, restore]) {
      await resetTimes();
      const { body } = await action("photo-01");
      expect(await touched()).toEqual(["folder-inbox"]);

      await resetTimes();
      await server.request("POST", `/changes/${body.change_id}/undo`, {});
      expect(await touched()).toEqual(["folder-inbox"]);
      await action("photo-01");
    }
  });

  it("폴더에 들고 나는 사진이 없을 때, 어떤 폴더의 시각도 바뀌지 않아야 한다", async () => {
    const { body } = await move("photo-01", "folder-keep");
    await move("photo-01", "folder-archive");
    await trash("photo-02");
    await resetTimes();

    await move("photo-03", "folder-inbox");
    await server.request("PATCH", "/photos", { photos: [{ id: "photo-03", set: { favorite: true } }] });
    await trash("photo-02");
    await restore("photo-03");
    await move("photo-02", "folder-keep");
    expect((await server.request("POST", `/changes/${body.change_id}/undo`, {})).status).toBe(409);

    expect(await touched()).toEqual([]);
  });

  it("폴더의 시각이 이번 요청보다 나중일 때, 옮기고 되돌려도 시각이 뒤로 가지 않아야 한다", async () => {
    const LATER = "2999-01-01T00:00:00Z";
    await (await server.env()).DB.prepare("UPDATE folders SET updated_at = ?").bind(LATER).run();
    const { body } = await move("photo-01", "folder-keep");
    await server.request("POST", `/changes/${body.change_id}/undo`, {});

    expect(new Set((await folders()).map(({ updated_at }) => updated_at))).toEqual(new Set([LATER]));
  });

  it("사진 변경이 실패했을 때, 폴더의 시각도 바뀌지 않아야 한다", async () => {
    await resetTimes();
    const { DB } = await server.env();
    const targets = [{ id: "photo-01", after: { folder_id: "folder-none" } }];

    await expect(changePhotos(DB, "edit", targets, 1)).rejects.toThrow("folder_not_found");
    expect(await touched()).toEqual([]);
  });

  it.each([OLD, "2999-01-01T00:00:00Z"])("폴더의 시각이 %s일 때 새 사진을 기록하면, 그 폴더만 더 나중 시각이 되고 이미 있는 사진이면 그대로여야 한다", async (time) => {
    const content = "새 사진";
    const hash = (algorithm: string) => createHash(algorithm).update(content).digest("hex");
    const identity = { sha256: hash("sha256"), file_name: "a.heic" };
    const { uploads } = (await server.request("POST", "/uploads", identity)).body;
    for (const { url, method, headers } of Object.values<Json>(uploads)) await fetch(url, { method, headers, body: content });
    // blur_score는 폰이 따로 올리는 값이라(POST /photos/blur) 사진을 기록할 때는 보내지 않는다.
    const { id, r2_key, thumb_sm_key, thumb_lg_key, imported_at, deleted_at, place_detail, blur_score, ...base } = library.photos![0]!;
    const photo = { ...base, ...identity, md5: hash("md5"), bytes: Buffer.byteLength(content) };

    await (await server.env()).DB.prepare("UPDATE folders SET updated_at = ?").bind(time).run();
    expect((await server.request("POST", "/photos", { ...photo, folder_id: "folder-keep" })).status).toBe(201);
    const changed = (await folders()).filter(({ updated_at }) => updated_at !== time).map(({ id }) => id);
    expect(changed).toEqual(time === OLD ? ["folder-keep"] : []);

    await resetTimes();
    expect((await server.request("POST", "/photos", { ...photo, folder_id: "folder-blog" })).status).toBe(200);
    expect(await touched()).toEqual([]);
  });
});

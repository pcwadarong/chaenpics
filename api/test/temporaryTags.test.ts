import { describe, expect, it } from "vitest";
import { needsCleanup } from "../src/routes/temporaryTags.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
const { request } = server;

const DAY = 24 * 60 * 60 * 1000;
const utc = (time: number) => new Date(time).toISOString().replace(/\.\d{3}Z$/, "Z");
const daysAgo = (days: number) => utc(Date.now() - days * DAY);

const rows = async (path: string): Promise<Json[]> => (await server.readAll(path)).pages.flat();
const tag = async (id: string) => (await rows("/tags")).find((row) => row.id === id);
const photosTagged = async (tagId: string) =>
  (await rows("/photo-tags")).filter(({ tag_id }) => tag_id === tagId).map(({ photo_id }) => photo_id as string).sort();
const revision = async () => (await request("GET", "/tags")).body.revision;
const sql = async (text: string, ...values: unknown[]) =>
  (await server.env()).DB.prepare(text)
    .bind(...values)
    .run();
const count = async (table: string, where = "TRUE") =>
  (await server.env()).DB.prepare(`SELECT count(*) AS n FROM ${table} WHERE ${where}`).first<number>("n");

/** 시드에 없는 임시 태그를 만들고 사진에 붙인다. 만든 날은 시험마다 정한다. */
async function temporaryTag(id: string, createdAt: string | null, photoIds: string[] = [], kind = "topic", status = "temporary") {
  await sql("INSERT INTO tags (id, kind, name, status, created_at) VALUES (?, ?, ?, ?, ?)", id, kind, `이름-${id}`, status, createdAt);
  for (const photoId of photoIds) await sql("INSERT INTO photo_tags (photo_id, tag_id) VALUES (?, ?)", photoId, id);
}

const remove = (tags: { id: string; photo_ids: string[] }[], confirmed_count?: number, change_id: string = crypto.randomUUID()) =>
  request("POST", "/temporary-tags/remove", { change_id, tags, confirmed_count });
const keep = (tag_ids: string[]) => request("POST", "/temporary-tags/keep", { tag_ids });
const undo = (changeId: string, confirmed_count?: number) => request("POST", `/changes/${changeId}/undo`, { confirmed_count });

/** 태그, 사진에 붙은 태그, 사진 전부. 바뀌지 않았는지 볼 때 쓴다. */
const snapshot = async () => ({
  tags: await rows("/tags"),
  photoTags: (await rows("/photo-tags")).map(({ photo_id, tag_id }) => `${photo_id}:${tag_id}`).sort(),
  photos: await count("photos"),
  trash: await count("photos", "deleted_at IS NOT NULL"),
});

describe("만든 날", () => {
  it("칸을 더하기 전부터 있던 태그는, 만든 날이 비어 있어야 한다", async () => {
    const tags = await rows("/tags");
    expect(tags.length).toBeGreaterThan(0);
    expect(tags.every((row) => "created_at" in row)).toBe(true);
    expect(await tag("tag-low-sun")).toMatchObject({ status: "temporary", created_at: null });
  });

  it("새 태그를 만들었을 때, 서버가 초까지만 있는 UTC로 만든 날을 넣어야 한다", async () => {
    const before = Date.now() - 1000;
    const { status, body } = await request("POST", "/tags", { kind: "topic", name: "물결" });

    expect(status).toBe(201);
    expect(body.created_at).toMatch(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/);
    expect(Date.parse(body.created_at)).toBeGreaterThanOrEqual(before);
    expect(Date.parse(body.created_at)).toBeLessThanOrEqual(Date.now());
    expect((await tag(body.id))!.created_at).toBe(body.created_at);
  });

  it("반려동물을 더했을 때, 정리 대상이 아니라 만든 날을 넣지 않아야 한다", async () => {
    const { body } = await request("POST", "/people", { kind: "pet", name: "보리" });
    expect(body.created_at).toBeNull();
  });
});

describe("지울지 물을 임시 태그", () => {
  const NOW = "2026-12-21T00:00:00Z";
  const target = async (id: string, now = NOW) =>
    (await (await server.env()).DB.prepare(`SELECT ${needsCleanup("t", "?2")} AS yes FROM tags t WHERE t.id = ?1`)
      .bind(id, now)
      .first<number>("yes")) === 1;

  it.each([
    ["29일", "2026-11-22T00:00:00Z", false],
    ["30일에서 1초 모자람", "2026-11-21T00:00:01Z", false],
    ["정확히 30일", "2026-11-21T00:00:00Z", false],
    ["30일에서 1초 지남", "2026-11-20T23:59:59Z", true],
    ["31일", "2026-11-20T00:00:00Z", true],
    ["만든 날 없음", null, false],
  ])("만든 지 %s(%s)일 때, 대상인지는 %s여야 한다", async (_, createdAt, expected) => {
    await temporaryTag("tag-new", createdAt, ["photo-01"]);
    expect(await target("tag-new")).toBe(expected);
  });

  it("다른 시간대로 적은 지금 시각으로 물어도, 흐른 시간으로 세어야 한다", async () => {
    await temporaryTag("tag-new", "2026-11-21T00:00:00Z");
    expect(await target("tag-new", "2026-12-21T09:00:00+09:00")).toBe(false);
    expect(await target("tag-new", "2026-12-21T09:00:01+09:00")).toBe(true);
  });

  it("4장에 붙었을 때는 대상이고, 휴지통 사진을 더해 5장이면 대상이 아니어야 한다", async () => {
    await temporaryTag("tag-new", "2026-10-01T00:00:00Z", ["photo-01", "photo-02", "photo-03", "photo-04"]);
    expect(await target("tag-new")).toBe(true);

    await sql("UPDATE photos SET deleted_at = ? WHERE id = 'photo-05'", NOW);
    await sql("INSERT INTO photo_tags (photo_id, tag_id) VALUES ('photo-05', 'tag-new')");
    expect(await target("tag-new")).toBe(false);
  });

  it.each([
    ["고정 태그", "topic", "fixed"],
    ["사람", "person", "temporary"],
    ["반려동물", "pet", "temporary"],
  ])("%s는 오래되고 적게 써도 대상이 아니어야 한다", async (_, kind, status) => {
    await temporaryTag("tag-new", "2026-10-01T00:00:00Z", [], kind, status);
    expect(await target("tag-new")).toBe(false);
  });
});

describe("지우기", () => {
  it("31일 지난 임시 태그를 지웠을 때, 태그만 없어지고 휴지통 사진까지 떨어지며 사진은 그대로여야 한다", async () => {
    await sql("UPDATE photos SET deleted_at = ? WHERE id = 'photo-02'", daysAgo(1));
    const createdAt = daysAgo(31);
    await temporaryTag("tag-old", createdAt, ["photo-01", "photo-02"]);
    const before = await snapshot();
    const firstRevision = await revision();

    const { status, body } = await remove([{ id: "tag-old", photo_ids: ["photo-02", "photo-01"] }], 2);

    expect(status).toBe(200);
    expect(body).toMatchObject({
      changed_count: 2,
      tags: [{ id: "tag-old", kind: "topic", name: "이름-tag-old", status: "temporary", created_at: createdAt }],
      photo_ids: ["photo-01", "photo-02"],
    });
    expect(body.change_id).toEqual(expect.any(String));
    expect(body.photo_tags.some(({ tag_id }: Json) => tag_id === "tag-old")).toBe(false);
    expect(await tag("tag-old")).toBeUndefined();
    expect(await photosTagged("tag-old")).toEqual([]);
    expect(await count("photos")).toBe(before.photos);
    expect(await count("photos", "deleted_at IS NOT NULL")).toBe(before.trash);
    expect(await revision()).not.toBe(firstRevision);
  });

  it("앱 목데이터의 파도 태그를 앱이 본 사진과 함께 보내면, 지워져야 한다", async () => {
    expect(await tag("tag-wave")).toMatchObject({ status: "temporary", created_at: "2026-10-01T03:00:00Z" });
    const photoIds = await photosTagged("tag-wave");

    expect((await remove([{ id: "tag-wave", photo_ids: photoIds }], photoIds.length)).status).toBe(200);
    expect(await tag("tag-wave")).toBeUndefined();
  });

  it("어느 사진에도 붙지 않은 태그는, 0장을 확인하고 지울 수 있어야 한다", async () => {
    await temporaryTag("tag-old", daysAgo(31));

    const { status, body } = await remove([{ id: "tag-old", photo_ids: [] }], 0);

    expect(status).toBe(200);
    expect(body).toMatchObject({ changed_count: 0, photo_ids: [] });
    expect(await tag("tag-old")).toBeUndefined();
  });

  it("여러 태그를 한 번에 지웠을 때, 겹치는 사진은 한 번만 세어 확인받아야 한다", async () => {
    await temporaryTag("tag-a", daysAgo(40), ["photo-01", "photo-02"]);
    await temporaryTag("tag-b", daysAgo(40), ["photo-02", "photo-03"]);
    const tags = [
      { id: "tag-a", photo_ids: ["photo-01", "photo-02"] },
      { id: "tag-b", photo_ids: ["photo-02", "photo-03"] },
    ];

    expect(await remove(tags, 4)).toMatchObject({ status: 409, body: { error: "confirmation_required", target_count: 3 } });
    const { status, body } = await remove(tags, 3);

    expect(status).toBe(200);
    expect(body.photo_ids).toEqual(["photo-01", "photo-02", "photo-03"]);
    expect(await tag("tag-a")).toBeUndefined();
    expect(await tag("tag-b")).toBeUndefined();
  });

  it.each([
    ["만든 지 29일", () => temporaryTag("tag-x", daysAgo(29), ["photo-01"])],
    ["만든 날 없음", () => temporaryTag("tag-x", null, ["photo-01"])],
    ["고정 태그", () => temporaryTag("tag-x", daysAgo(31), ["photo-01"], "topic", "fixed")],
    ["5장에 붙음", () => temporaryTag("tag-x", daysAgo(31), ["photo-01", "photo-02", "photo-03", "photo-04", "photo-05"])],
  ])("%s인 태그가 섞이면, 하나도 지우지 않고 409 not_cleanup_target이어야 한다", async (_, setUp) => {
    await setUp();
    await temporaryTag("tag-ok", daysAgo(31), ["photo-06"]);
    const photoIds = await photosTagged("tag-x");
    const before = await snapshot();

    const { status, body } = await remove(
      [
        { id: "tag-ok", photo_ids: ["photo-06"] },
        { id: "tag-x", photo_ids: photoIds },
      ],
      1 + photoIds.length,
    );

    expect(status).toBe(409);
    expect(body).toEqual({ error: "not_cleanup_target", tag_ids: ["tag-x"] });
    expect(await snapshot()).toEqual(before);
  });

  it.each([["person"], ["pet"]])("%s 태그를 보내면, 하나도 지우지 않고 400이어야 한다", async (kind) => {
    await temporaryTag("tag-x", daysAgo(31), [], kind);
    const before = await snapshot();

    const { status, body } = await remove([{ id: "tag-x", photo_ids: [] }], 0);

    expect(status).toBe(400);
    expect(body.error).toBe("invalid_body");
    expect(await snapshot()).toEqual(before);
  });

  it("지우는 중인 사진에 붙어 있으면, 하나도 지우지 않고 409 photo_purging이어야 한다", async () => {
    await temporaryTag("tag-a", daysAgo(31), ["photo-01", "photo-02"]);
    await sql("UPDATE photos SET deleted_at = ?, purge_run_id = 'run' WHERE id = 'photo-02'", daysAgo(31));
    const before = await snapshot();

    expect(await remove([{ id: "tag-a", photo_ids: ["photo-01", "photo-02"] }], 2)).toEqual({
      status: 409,
      body: { error: "photo_purging", photo_ids: ["photo-02"] },
    });
    expect(await snapshot()).toEqual(before);
  });

  it("없는 태그면 404 tag_not_found여야 한다", async () => {
    expect(await remove([{ id: "tag-none", photo_ids: [] }], 0)).toEqual({
      status: 404,
      body: { error: "tag_not_found", tag_ids: ["tag-none"] },
    });
  });

  it("확인한 뒤 다른 사진에 붙었거나 떨어졌으면, 하나도 지우지 않고 409 tags_changed여야 한다", async () => {
    await temporaryTag("tag-a", daysAgo(31), ["photo-01", "photo-02"]);
    const before = await snapshot();

    for (const photoIds of [["photo-01"], ["photo-01", "photo-03"], ["photo-01", "photo-02", "photo-03"]]) {
      const { status, body } = await remove([{ id: "tag-a", photo_ids: photoIds }], photoIds.length);
      expect(status).toBe(409);
      expect(body).toEqual({ error: "tags_changed", tag_ids: ["tag-a"] });
    }
    expect(await snapshot()).toEqual(before);
  });

  it("한 장이어도 확인한 장 수가 없으면, 지우지 않고 409 confirmation_required여야 한다", async () => {
    await temporaryTag("tag-a", daysAgo(31), ["photo-01"]);

    expect(await remove([{ id: "tag-a", photo_ids: ["photo-01"] }])).toMatchObject({
      status: 409,
      body: { error: "confirmation_required", target_count: 1 },
    });
    expect(await tag("tag-a")).toBeDefined();
  });

  it("change_id가 없거나 같은 태그를 두 번 보내면 400이어야 한다", async () => {
    await temporaryTag("tag-a", daysAgo(31));
    const withoutId = await request("POST", "/temporary-tags/remove", { tags: [{ id: "tag-a", photo_ids: [] }], confirmed_count: 0 });
    const twice = await remove(
      [
        { id: "tag-a", photo_ids: [] },
        { id: "tag-a", photo_ids: [] },
      ],
      0,
    );

    expect(withoutId.status).toBe(400);
    expect(twice.status).toBe(400);
    expect(await tag("tag-a")).toBeDefined();
  });
});

describe("지운 것 되돌리기", () => {
  it("되돌렸을 때, 같은 id, 이름, 상태, 만든 날로 돌아오고 원래 사진에 다시 붙어야 한다", async () => {
    await sql("UPDATE photos SET deleted_at = ? WHERE id = 'photo-02'", daysAgo(1));
    await temporaryTag("tag-old", daysAgo(31), ["photo-01", "photo-02"]);
    const original = await tag("tag-old");
    const { body } = await remove([{ id: "tag-old", photo_ids: ["photo-01", "photo-02"] }], 2);

    expect(await undo(body.change_id, 1)).toMatchObject({ status: 409, body: { error: "confirmation_required", target_count: 2 } });
    const undone = await undo(body.change_id, 2);

    expect(undone.status).toBe(200);
    expect(await tag("tag-old")).toEqual(original);
    expect(await photosTagged("tag-old")).toEqual(["photo-01", "photo-02"]);
    expect(await undo(body.change_id, 2)).toMatchObject({ status: 409, body: { error: "already_undone" } });
  });

  it("지운 뒤 그 사진을 비우기 시작했으면, 되돌리지 않고 409 photo_purging이어야 한다", async () => {
    await temporaryTag("tag-old", daysAgo(31), ["photo-01", "photo-02"]);
    const { body } = await remove([{ id: "tag-old", photo_ids: ["photo-01", "photo-02"] }], 2);
    await sql("UPDATE photos SET deleted_at = ?, purge_run_id = 'run' WHERE id = 'photo-02'", daysAgo(31));
    const before = await snapshot();

    expect(await undo(body.change_id, 2)).toEqual({ status: 409, body: { error: "photo_purging", photo_ids: ["photo-02"] } });
    expect(await snapshot()).toEqual(before);
  });

  it("0장에 붙은 태그를 되돌렸을 때도, 태그가 돌아와야 한다", async () => {
    await temporaryTag("tag-old", daysAgo(31));
    const original = await tag("tag-old");
    const { body } = await remove([{ id: "tag-old", photo_ids: [] }], 0);

    expect((await undo(body.change_id)).status).toBe(200);
    expect(await tag("tag-old")).toEqual(original);
  });

  it.each([["topic"], ["mood"]])(
    "그사이에 같은 이름의 %s 태그를 만들었으면, 되돌리지 않고 409 tag_name_taken이어야 한다",
    async (kind) => {
      await temporaryTag("tag-old", daysAgo(31), ["photo-01"]);
      const { body } = await remove([{ id: "tag-old", photo_ids: ["photo-01"] }], 1);
      const created = (await request("POST", "/tags", { kind, name: "이름-tag-old" })).body;
      const before = await snapshot();

      const { status, body: error } = await undo(body.change_id);

      expect(status).toBe(409);
      expect(error).toEqual({ error: "tag_name_taken", tag: created });
      expect(await snapshot()).toEqual(before);
    },
  );

  it("같은 이름의 사람이 생겼어도, 사람과는 이름이 겹쳐도 되므로 되돌려야 한다", async () => {
    await temporaryTag("tag-old", daysAgo(31));
    const { body } = await remove([{ id: "tag-old", photo_ids: [] }], 0);
    await request("POST", "/people", { kind: "pet", name: "이름-tag-old" });

    expect((await undo(body.change_id)).status).toBe(200);
    expect(await tag("tag-old")).toBeDefined();
  });
});

describe("지우기를 다시 보냈을 때", () => {
  it("같은 change_id와 같은 내용이면, 다시 지우지 않고 처음 결과를 replayed로 주어야 한다", async () => {
    await temporaryTag("tag-old", daysAgo(31), ["photo-01"]);
    const tags = [{ id: "tag-old", photo_ids: ["photo-01"] }];
    const changeId = crypto.randomUUID();
    const first = await remove(tags, 1, changeId);
    const firstRevision = await revision();

    const again = await remove(tags, 1, changeId.toUpperCase());

    expect(again.status).toBe(200);
    expect(again.body).toEqual({ ...first.body, replayed: true, undone: false });
    expect(await revision()).toBe(firstRevision);
  });

  it("되돌린 뒤에 다시 보내면, 지우지 않고 undone을 알려야 한다", async () => {
    await temporaryTag("tag-old", daysAgo(31), ["photo-01"]);
    const tags = [{ id: "tag-old", photo_ids: ["photo-01"] }];
    const changeId = crypto.randomUUID();
    await remove(tags, 1, changeId);
    await undo(changeId);

    const again = await remove(tags, 1, changeId);

    expect(again.body).toMatchObject({ replayed: true, undone: true });
    expect(await tag("tag-old")).toBeDefined();
  });

  it("같은 change_id로 다른 내용을 보내면, 409 change_id_reused여야 한다", async () => {
    await temporaryTag("tag-a", daysAgo(31), ["photo-01"]);
    await temporaryTag("tag-b", daysAgo(31));
    const changeId = crypto.randomUUID();
    await remove([{ id: "tag-a", photo_ids: ["photo-01"] }], 1, changeId);

    expect(await remove([{ id: "tag-b", photo_ids: [] }], 0, changeId)).toMatchObject({
      status: 409,
      body: { error: "change_id_reused" },
    });
    expect(await tag("tag-b")).toBeDefined();
  });

  it("거절된 요청은 기록하지 않아서, 고친 뒤 같은 change_id로 다시 보낼 수 있어야 한다", async () => {
    await temporaryTag("tag-a", daysAgo(31), ["photo-01"]);
    const changeId = crypto.randomUUID();
    expect((await remove([{ id: "tag-a", photo_ids: ["photo-01"] }], 2, changeId)).status).toBe(409);

    expect((await remove([{ id: "tag-a", photo_ids: ["photo-01"] }], 1, changeId)).status).toBe(200);
  });
});

describe("남기기", () => {
  it("31일 지난 임시 태그를 남겼을 때, 고정 태그가 되고 만든 날은 그대로여야 한다", async () => {
    const createdAt = daysAgo(31);
    await temporaryTag("tag-old", createdAt, ["photo-01"]);
    const firstRevision = await revision();

    const { status, body } = await keep(["tag-old"]);

    expect(status).toBe(200);
    expect(body).toEqual({ tags: [{ ...(await tag("tag-old")), status: "fixed" }] });
    expect(await tag("tag-old")).toMatchObject({ status: "fixed", created_at: createdAt });
    expect(await photosTagged("tag-old")).toEqual(["photo-01"]);
    expect(await revision()).not.toBe(firstRevision);
  });

  it("다시 보냈을 때, 이미 고정이면 바꾸지 않고 지금 값을 주어야 한다", async () => {
    await temporaryTag("tag-old", daysAgo(31));
    const first = await keep(["tag-old"]);
    const firstRevision = await revision();

    const again = await keep(["tag-old"]);

    expect(again).toEqual(first);
    expect(await revision()).toBe(firstRevision);
  });

  it("남긴 태그는 되돌리기 대상이 아니어야 한다", async () => {
    await temporaryTag("tag-old", daysAgo(31));
    await keep(["tag-old"]);
    const { change_id } = (await (await server.env()).DB.prepare(
      "SELECT change_id FROM person_changes WHERE action = 'keep'",
    ).first<{ change_id: string }>())!;

    expect(await undo(change_id)).toMatchObject({ status: 404, body: { error: "change_not_found" } });
  });

  it.each([
    ["만든 지 29일", daysAgo(29), ["photo-01"]],
    ["만든 날 없음", null, ["photo-01"]],
    ["5장에 붙음", daysAgo(31), ["photo-01", "photo-02", "photo-03", "photo-04", "photo-05"]],
  ])("%s인 임시 태그가 섞이면, 하나도 바꾸지 않고 409 not_cleanup_target이어야 한다", async (_, createdAt, photoIds) => {
    await temporaryTag("tag-x", createdAt, photoIds);
    await temporaryTag("tag-ok", daysAgo(31));
    const before = await snapshot();

    expect(await keep(["tag-ok", "tag-x"])).toEqual({ status: 409, body: { error: "not_cleanup_target", tag_ids: ["tag-x"] } });
    expect(await snapshot()).toEqual(before);
  });

  it("사람이나 반려동물이면 400, 없으면 404여야 한다", async () => {
    await temporaryTag("tag-ok", daysAgo(31));
    const before = await snapshot();

    expect((await keep(["tag-ok", "tag-mom"])).body.error).toBe("invalid_body");
    expect(await keep(["tag-ok", "tag-none"])).toEqual({ status: 404, body: { error: "tag_not_found", tag_ids: ["tag-none"] } });
    expect(await snapshot()).toEqual(before);
  });
});

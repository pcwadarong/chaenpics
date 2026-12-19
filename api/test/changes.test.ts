import { describe, expect, it } from "vitest";
import { useServer, type Json } from "./server.ts";

const server = useServer();

const photo = async (id: string) => (await server.request("GET", `/photos/${id}`)).body;
const idsIn = async (folderId: string) =>
  (await server.request("GET", `/folders/${folderId}/photos`)).body.map(({ id }: Json) => id);
const edit = (photos: Json[], confirmed_count?: number) =>
  server.request("PATCH", "/photos", { photos, confirmed_count });
const move = (ids: string[], folder_id: string) =>
  edit(
    ids.map((id) => ({ id, set: { folder_id } })),
    ids.length,
  );

const UTC_SECONDS = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/;

describe("PATCH /photos", () => {
  it("값 몇 개만 보냈을 때, 그 값만 바뀌고 나머지는 그대로여야 한다", async () => {
    const before = await photo("photo-01");
    const set = {
      favorite: true,
      film_stock: "Gold 200",
      roll_no: "08",
      taken_at_override: "2026-10-01T15:30:00Z",
      location_override: { lat: 33.5, lng: 126.5 },
      place_name: "제주",
    };
    const { status, body } = await edit([{ id: "photo-01", set }]);

    expect(status).toBe(200);
    expect(body.photos).toStrictEqual([{ ...before, ...set }]);
    expect(await photo("photo-01")).toStrictEqual({ ...before, ...set });
  });

  it("null을 보냈을 때, 바꾼 값은 지워지고 원래 파일 날짜는 남아야 한다", async () => {
    const before = await photo("photo-40");
    expect(before.taken_at_override).not.toBeNull();
    await edit([{ id: "photo-40", set: { taken_at_override: null } }]);

    expect(await photo("photo-40")).toStrictEqual({ ...before, taken_at_override: null });
  });

  it("폴더를 바꿨을 때, 사진은 원래 폴더에서 빠지고 새 폴더에만 있어야 한다", async () => {
    await move(["photo-01"], "folder-keep");

    expect(await idsIn("folder-inbox")).not.toContain("photo-01");
    expect(await idsIn("folder-keep")).toContain("photo-01");
  });

  it("사진마다 다른 값을 보냈을 때, 한 번의 작업으로 각각 바뀌고 한 번에 되돌려져야 한다", async () => {
    const before = [await photo("photo-01"), await photo("photo-02")];
    const { body } = await edit(
      [
        { id: "photo-01", set: { taken_at_override: "2026-12-18T12:10:00Z" } },
        { id: "photo-02", set: { taken_at_override: "2026-12-18T12:11:00Z", favorite: true } },
      ],
      2,
    );
    expect(body.photos.map((p: Json) => p.taken_at_override)).toEqual(["2026-12-18T12:10:00Z", "2026-12-18T12:11:00Z"]);

    const undone = await server.request("POST", `/changes/${body.change_id}/undo`);
    expect(undone.status).toBe(200);
    expect([await photo("photo-01"), await photo("photo-02")]).toStrictEqual(before);
  });

  it.each([undefined, 1, 3])("두 장인데 확인한 장 수가 %s일 때, 아무것도 바꾸지 않고 실제 장 수를 알려야 한다", async (count) => {
    const photos = ["photo-01", "photo-02"].map((id) => ({ id, set: { folder_id: "folder-keep" } }));

    expect(await edit(photos, count)).toEqual({
      status: 409,
      body: { error: "confirmation_required", target_count: 2 },
    });
    expect(await idsIn("folder-keep")).toHaveLength(6);
  });

  it("없는 사진이나 폴더가 섞였을 때, 있는 사진도 바꾸지 않고 무엇이 없는지 알려야 한다", async () => {
    expect((await move(["photo-01", "photo-none"], "folder-keep")).body).toEqual({
      error: "photo_not_found",
      photo_ids: ["photo-none"],
    });
    expect((await move(["photo-01"], "folder-none")).body).toEqual({
      error: "folder_not_found",
      folder_ids: ["folder-none"],
    });
    expect((await photo("photo-01")).folder_id).toBe("folder-inbox");
  });

  it.each([
    ["원래 파일 날짜", { taken_at_original: "2026-10-01T00:00:00Z" }],
    ["휴지통 시각", { deleted_at: "2020-01-01T00:00:00Z" }],
    ["초 아래 자리가 있는 시각", { taken_at_override: "2026-10-01T00:00:00.123Z" }],
    ["UTC가 아닌 시각", { taken_at_override: "2026-10-01T09:00:00+09:00" }],
    ["달력에 없는 날짜", { taken_at_override: "2026-02-30T00:00:00Z" }],
    ["빈 수정", {}],
  ])("%s을(를) 보냈을 때, 400으로 거절해야 한다", async (_, set) => {
    expect((await edit([{ id: "photo-01", set }])).status).toBe(400);
  });

  it("JSON이 아니거나 같은 사진이 두 번 들었을 때, 400으로 거절해야 한다", async () => {
    expect((await server.request("PATCH", "/photos")).body).toEqual({ error: "invalid_json" });
    expect((await move(["photo-01", "photo-01"], "folder-keep")).status).toBe(400);
  });
});

describe("POST /photos/trash, POST /photos/restore", () => {
  const trash = (photo_ids: string[], confirmed_count = photo_ids.length) =>
    server.request("POST", "/photos/trash", { photo_ids, confirmed_count });
  const restore = (photo_ids: string[], confirmed_count = photo_ids.length) =>
    server.request("POST", "/photos/restore", { photo_ids, confirmed_count });

  it("휴지통에 넣었을 때, 폴더에서는 빠지지만 한 장 읽기로는 나와야 한다", async () => {
    const before = await photo("photo-01");
    const { body } = await trash(["photo-01"]);

    expect(body.changed_count).toBe(1);
    expect(await idsIn("folder-inbox")).not.toContain("photo-01");
    expect(await photo("photo-01")).toStrictEqual({ ...before, deleted_at: expect.stringMatching(UTC_SECONDS) });
  });

  it("복구했을 때, 사진은 원래 폴더에 다시 나와야 한다", async () => {
    const before = await photo("photo-01");
    await trash(["photo-01"]);
    await restore(["photo-01"]);

    expect(await photo("photo-01")).toStrictEqual(before);
    expect(await idsIn("folder-inbox")).toContain("photo-01");
  });

  it("이미 휴지통에 있는 사진을 또 넣었을 때, 넣은 시각은 처음 그대로여야 한다", async () => {
    const { DB } = await server.env();
    await DB.prepare("UPDATE photos SET deleted_at = '2026-12-01T00:00:00Z' WHERE id = 'photo-01'").run();

    const again = await trash(["photo-01"]);
    expect(again.body).toMatchObject({ change_id: null, changed_count: 0 });
    expect((await photo("photo-01")).deleted_at).toBe("2026-12-01T00:00:00Z");

    expect((await trash(["photo-01", "photo-02"])).body.changed_count).toBe(1);
    expect((await photo("photo-01")).deleted_at).toBe("2026-12-01T00:00:00Z");
  });

  it.each(["trash", "restore"])("여러 장을 확인 없이 %s로 보냈을 때, 실제 장 수를 알리고 거절해야 한다", async (action) => {
    const photo_ids = ["photo-01", "photo-02"];
    expect(await server.request("POST", `/photos/${action}`, { photo_ids })).toEqual({
      status: 409,
      body: { error: "confirmation_required", target_count: 2 },
    });
    expect(await idsIn("folder-inbox")).toHaveLength(10);
  });

  it("복구를 되돌렸을 때, 30일은 예전 시각이 아니라 되돌린 때부터 세어야 한다", async () => {
    const { DB } = await server.env();
    await DB.prepare("UPDATE photos SET deleted_at = '2020-01-01T00:00:00Z' WHERE id = 'photo-01'").run();
    const { body } = await restore(["photo-01"]);
    const startedAt = Date.now() - 1000;
    await server.request("POST", `/changes/${body.change_id}/undo`);

    expect(Date.parse((await photo("photo-01")).deleted_at)).toBeGreaterThanOrEqual(startedAt);
  });
});

describe("POST /changes/:id/undo", () => {
  const undo = (changeId: string) => server.request("POST", `/changes/${changeId}/undo`);
  const ids = ["photo-01", "photo-02", "photo-03"];

  it("여러 장을 옮긴 뒤 되돌렸을 때, 모두 원래 폴더로 돌아가고 바꾸기 전 값이 기록에 남아야 한다", async () => {
    const { body } = await move(ids, "folder-keep");
    expect(await idsIn("folder-inbox")).toHaveLength(7);

    expect((await undo(body.change_id)).body.changed_count).toBe(3);
    expect(await idsIn("folder-inbox")).toEqual(expect.arrayContaining(ids));

    const { DB } = await server.env();
    const { results } = await DB.prepare("SELECT * FROM photo_changes ORDER BY photo_id").all();
    expect(results).toHaveLength(3);
    expect(results[0]).toEqual({
      change_id: body.change_id,
      photo_id: "photo-01",
      action: "edit",
      before_json: '{"folder_id":"folder-inbox"}',
      after_json: '{"folder_id":"folder-keep"}',
      changed_at: expect.stringMatching(UTC_SECONDS),
      undone_at: expect.stringMatching(UTC_SECONDS),
    });
  });

  it("휴지통에 넣은 것을 되돌렸을 때, 사진은 다시 폴더에 나와야 한다", async () => {
    const { body } = await server.request("POST", "/photos/trash", { photo_ids: ids, confirmed_count: 3 });
    await undo(body.change_id);

    expect(await idsIn("folder-inbox")).toHaveLength(10);
  });

  it("그 뒤에 같은 값을 또 바꾼 사진이 있을 때, 아무것도 바꾸지 않고 어떤 사진인지 알려야 한다", async () => {
    const first = await move(ids, "folder-keep");
    const second = await move(["photo-02"], "folder-archive");

    expect(await undo(first.body.change_id)).toEqual({
      status: 409,
      body: { error: "changed_later", photo_ids: ["photo-02"] },
    });
    expect((await photo("photo-01")).folder_id).toBe("folder-keep");
    expect((await photo("photo-02")).folder_id).toBe("folder-archive");

    expect((await undo(second.body.change_id)).status).toBe(200);
    expect((await undo(first.body.change_id)).status).toBe(200);
    expect(await idsIn("folder-inbox")).toHaveLength(10);
  });

  it("그 뒤에 다른 값만 바꿨을 때, 되돌려도 나중에 바꾼 값은 남아야 한다", async () => {
    const { body } = await move(["photo-01"], "folder-keep");
    await edit([{ id: "photo-01", set: { favorite: true } }]);

    expect((await undo(body.change_id)).status).toBe(200);
    expect(await photo("photo-01")).toMatchObject({ folder_id: "folder-inbox", favorite: true });
  });

  it("따옴표, 줄바꿈, 이모지, 소수 좌표, null을 바꿨을 때도, 바뀐 것으로 오해하지 않고 되돌려야 한다", async () => {
    const before = await photo("photo-40");
    const { body } = await edit([
      {
        id: "photo-40",
        set: {
          place_name: "애월\n\"카페\" \\ 'x' 🐶\u0007\u2028",
          location_override: { lat: 33.1234567890123, lng: 1e-7 },
          film_stock: null,
          favorite: false,
        },
      },
    ]);

    expect((await undo(body.change_id)).status).toBe(200);
    expect(await photo("photo-40")).toStrictEqual(before);
  });

  it("이미 되돌렸거나 없는 작업일 때, 각각 다른 에러로 알려야 한다", async () => {
    const { body } = await move(["photo-01"], "folder-keep");
    await undo(body.change_id);

    expect(await undo(body.change_id)).toEqual({ status: 409, body: { error: "already_undone" } });
    expect((await undo("none")).status).toBe(404);
  });

  it("수천 장을 한 번에 바꿨을 때도, 작업 하나로 기록되고 되돌려져야 한다", async () => {
    const { DB } = await server.env();
    await DB.prepare(
      `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 5000)
       INSERT INTO photos (id, folder_id, sha256, r2_key, thumb_sm_key, thumb_lg_key, mime, bytes, width, height, kind,
         favorite, taken_at_original, tz_offset, source, file_name, imported_at)
       SELECT 'bulk-' || i, 'folder-archive', 'bulk-' || i, 'bulk-' || i, '', '', mime, bytes, width, height, kind,
         favorite, taken_at_original, tz_offset, source, file_name, imported_at
       FROM n, photos p WHERE p.id = 'photo-01'`,
    ).run();
    const bulk = Array.from({ length: 5000 }, (_, i) => `bulk-${i + 1}`);

    const { body } = await move(bulk, "folder-keep");
    expect(body.changed_count).toBe(5000);
    expect((await undo(body.change_id)).body.changed_count).toBe(5000);
    expect(await idsIn("folder-archive")).toHaveLength(5008);
  });
});

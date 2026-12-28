import { describe, expect, it } from "vitest";
import { changePhotos, undoChange } from "../src/changes.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();

const photo = async (id: string) => (await server.request("GET", `/photos/${id}`)).body;
const idsIn = async (folderId: string) =>
  (await server.readAll(`/folders/${folderId}/photos`)).pages.flat().map(({ id }: Json) => id);
const edit = (photos: Json[], confirmed_count?: number) =>
  server.request("PATCH", "/photos", { photos, confirmed_count });
const move = (ids: string[], folder_id: string) =>
  edit(
    ids.map((id) => ({ id, set: { folder_id } })),
    ids.length,
  );

/** 코드가 쓰기(batch)를 시작하기 직전에 다른 요청을 끼워 넣는다. */
function beforeBatch(db: D1Database, interrupt: () => Promise<unknown>): D1Database {
  return {
    prepare: (sql: string) => db.prepare(sql),
    batch: async (statements: D1PreparedStatement[]) => {
      await interrupt();
      return db.batch(statements);
    },
  } as D1Database;
}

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
      place_detail: "애월읍 · 제주",
    };
    const { status, body } = await edit([{ id: "photo-01", set }]);

    expect(status).toBe(200);
    // 목록과 변경 응답에는 EXIF 원문과 "새 사진으로 저장"의 id가 없고, 휴지통의 폴더 칸(`trash_folder_id`)이 있다.
    const { exif_json, edit_save_id: _, ...listed } = before;
    expect(exif_json).not.toBeNull();
    expect(body.photos).toStrictEqual([{ ...listed, ...set, trash_folder_id: null }]);
    expect(await photo("photo-01")).toStrictEqual({ ...before, ...set });
  });

  it("수정, 휴지통, 복구, 되돌리기를 했을 때, 응답에 EXIF 원문은 없고 저장된 원문은 그대로여야 한다", async () => {
    const { exif_json } = await photo("photo-01");
    const edited = await edit([{ id: "photo-01", set: { favorite: true } }]);
    const photo_ids = ["photo-01"];
    const responses = [
      edited,
      await server.request("POST", `/changes/${edited.body.change_id}/undo`, {}),
      await server.request("POST", "/photos/trash", { photo_ids }),
      await server.request("POST", "/photos/restore", { photo_ids }),
    ];

    for (const { status, body } of responses) {
      expect([status, body.photos.length, "exif_json" in body.photos[0]]).toEqual([200, 1, false]);
    }
    expect((await photo("photo-01")).exif_json).toBe(exif_json);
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

    const undone = await server.request("POST", `/changes/${body.change_id}/undo`, { confirmed_count: 2 });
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
    ["빈 장소 이름", { place_detail: "" }],
    ["빈 수정", {}],
  ])("%s을(를) 보냈을 때, 400으로 거절해야 한다", async (_, set) => {
    expect((await edit([{ id: "photo-01", set }])).status).toBe(400);
  });

  it("JSON이 아니거나 같은 사진이 두 번 들었을 때, 400으로 거절해야 한다", async () => {
    expect((await server.request("PATCH", "/photos")).body).toEqual({ error: "invalid_json" });
    expect((await move(["photo-01", "photo-01"], "folder-keep")).status).toBe(400);
  });
});

describe("changePhotos", () => {
  it("사진을 바꾸다 실패했을 때, 바뀌지 않은 작업이 변경 기록에 남지 않아야 한다", async () => {
    const { DB } = await server.env();
    // 없는 폴더는 쓰기 전에 걸러지므로(0017) DB의 CHECK로 실패를 만든다.
    const targets = [{ id: "photo-01", after: { favorite: 2 } }];

    await expect(changePhotos(DB, "edit", targets, 1)).rejects.toThrow(/CHECK constraint/);
    expect(await DB.prepare("SELECT count(*) AS n FROM photo_changes").first("n")).toBe(0);
  });

  it("쓰기 직전에 한 장이 없어졌을 때, 나머지도 바꾸지 않아야 한다", async () => {
    const { DB } = await server.env();
    const db = beforeBatch(DB, () => DB.prepare("DELETE FROM photos WHERE id = 'photo-02'").run());
    const targets = ["photo-01", "photo-02"].map((id) => ({ id, after: { folder_id: "folder-keep" } }));

    await expect(changePhotos(db, "edit", targets, 2)).rejects.toMatchObject({ code: "photo_not_found" });
    expect((await photo("photo-01")).folder_id).toBe("folder-inbox");
  });
});

describe("요청 본문", () => {
  it.each(["text/plain", "application/x-www-form-urlencoded", "text/plain;application/json"])(
    "본문 형식이 %s일 때, 휴지통 작업을 실행하지 않고 415로 거절해야 한다",
    async (type) => {
      const body = JSON.stringify({ photo_ids: ["photo-01"] });
      const response = await server.fetch("/photos/trash", { method: "POST", headers: { "content-type": type }, body });

      expect(response.status).toBe(415);
      expect((await photo("photo-01")).deleted_at).toBeNull();
    },
  );

  it("본문이나 목록이 한도를 넘었을 때, 실행하지 않고 거절해야 한다", async () => {
    const photo_ids = Array.from({ length: 5_001 }, (_, i) => `p${i}`);
    expect((await server.request("POST", "/photos/trash", { photo_ids, confirmed_count: 5_001 })).status).toBe(400);
    expect((await server.request("POST", "/photos/trash", { photo_ids: ["a".repeat(1_900_000)] })).status).toBe(413);
  });

  it("한도인 5,000장의 모든 값을 바꾸고 되돌리고 휴지통에 넣었을 때, 본문과 D1의 제한에 걸리지 않아야 한다", async () => {
    const photo_ids = Array.from({ length: 5_000 }, () => crypto.randomUUID());
    const folder_id = crypto.randomUUID();
    const { DB } = await server.env();
    await DB.batch([
      DB.prepare("INSERT INTO folders (id, name, sort_order, offline_pinned, updated_at) VALUES (?, '새 폴더', 9, 0, '')").bind(folder_id),
      DB.prepare(
        `INSERT INTO photos (id, folder_id, sha256, r2_key, thumb_sm_key, thumb_lg_key, mime, bytes, width, height, kind,
           favorite, taken_at_original, tz_offset, source, file_name, imported_at)
         SELECT j.value, 'folder-archive', j.value, j.value, '', '', mime, bytes, width, height, kind,
           favorite, taken_at_original, tz_offset, source, file_name, imported_at
         FROM json_each(?) j, photos p WHERE p.id = 'photo-01'`,
      ).bind(JSON.stringify(photo_ids)),
    ]);
    const set = {
      folder_id,
      favorite: true,
      film_stock: "Kodak Portra 400",
      roll_no: "07",
      taken_at_override: "2026-10-01T15:30:00Z",
      location_override: { lat: 33.4631234, lng: 126.3091234 },
      place_name: "서귀포시 성산읍",
    };

    const edited = await edit(photo_ids.map((id) => ({ id, set })), 5_000);
    expect([edited.status, edited.body.changed_count]).toEqual([200, 5_000]);
    const undone = await server.request("POST", `/changes/${edited.body.change_id}/undo`, { confirmed_count: 5_000 });
    expect([undone.status, undone.body.changed_count]).toEqual([200, 5_000]);
    const trashed = await server.request("POST", "/photos/trash", { photo_ids, confirmed_count: 5_000 });
    expect([trashed.status, trashed.body.changed_count]).toEqual([200, 5_000]);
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
    await server.request("POST", `/changes/${body.change_id}/undo`, {});

    expect(Date.parse((await photo("photo-01")).deleted_at)).toBeGreaterThanOrEqual(startedAt);
  });
});

describe("POST /photos/trash에 남길 사진(keep_photo_id)을 함께 보냈을 때", () => {
  const GROUP = ["photo-01", "photo-02", "photo-03"];
  const trashKeeping = (photo_ids: string[], keep_photo_id: string, change_id: string = crypto.randomUUID()) =>
    server.request("POST", "/photos/trash", { photo_ids, keep_photo_id, confirmed_count: photo_ids.length, change_id });
  const trashed = async () =>
    (await server.readAll("/photos/trash")).pages.flat().map(({ id }: Json) => id as string).sort();

  /** 시드에는 비슷한 사진 묶음이 없어서 테스트마다 만든다. photo-04는 다른 묶음이다. */
  async function makeGroups() {
    const { DB } = await server.env();
    await DB.batch([
      DB.prepare(
        "INSERT INTO similar_groups (id, stacked, cover_photo_id) VALUES ('group-a', 1, 'photo-01'), ('group-b', 1, 'photo-04')",
      ),
      DB.prepare(
        `INSERT INTO similar_members VALUES ('group-a', 'photo-01', 0, 1), ('group-a', 'photo-02', 0.1, 0),
           ('group-a', 'photo-03', 0.2, 0), ('group-b', 'photo-04', 0, 1), ('group-b', 'photo-05', 0.1, 0)`,
      ),
    ]);
  }

  it("남길 사진이 같은 묶음에 있고 휴지통 밖이면, 나머지만 휴지통에 넣어야 한다", async () => {
    await makeGroups();
    const { status, body } = await trashKeeping(["photo-02", "photo-03"], "photo-01");

    expect([status, body.changed_count]).toEqual([200, 2]);
    expect(await trashed()).toEqual(["photo-02", "photo-03"]);
  });

  it("남길 사진이 지울 목록에 들어 있으면, 아무것도 휴지통에 넣지 않고 400이어야 한다", async () => {
    await makeGroups();
    const { status, body } = await trashKeeping(GROUP, "photo-01");

    expect([status, body.error]).toEqual([400, "invalid_body"]);
    expect(await trashed()).toEqual([]);
  });

  it("남길 사진이 이미 휴지통에 있으면, 아무것도 넣지 않고 409 kept_photo_trashed로 알려야 한다", async () => {
    await makeGroups();
    await server.request("POST", "/photos/trash", { photo_ids: ["photo-01"] });
    const changeId = crypto.randomUUID();

    expect(await trashKeeping(["photo-02", "photo-03"], "photo-01", changeId)).toEqual({
      status: 409,
      body: { error: "kept_photo_trashed", photo_ids: ["photo-01"] },
    });
    expect(await trashed()).toEqual(["photo-01"]);

    // 거절한 요청은 기록하지 않아서, 남길 사진을 꺼낸 뒤 같은 id로 다시 보내면 이번에 넣는다.
    await server.request("POST", "/photos/restore", { photo_ids: ["photo-01"] });
    expect((await trashKeeping(["photo-02", "photo-03"], "photo-01", changeId)).body.changed_count).toBe(2);
  });

  it("남길 사진과 같은 묶음이 아닌 사진이 섞이면, 아무것도 넣지 않고 409 not_in_group으로 그 사진을 알려야 한다", async () => {
    await makeGroups();

    expect(await trashKeeping(["photo-02", "photo-05", "photo-06"], "photo-01")).toEqual({
      status: 409,
      body: { error: "not_in_group", photo_ids: ["photo-05", "photo-06"] },
    });
    expect(await trashed()).toEqual([]);
  });

  it("남길 사진이 없는 사진이면, 아무것도 넣지 않고 404로 알려야 한다", async () => {
    await makeGroups();

    expect(await trashKeeping(["photo-02"], "photo-none")).toEqual({
      status: 404,
      body: { error: "photo_not_found", photo_ids: ["photo-none"] },
    });
    expect(await trashed()).toEqual([]);
  });

  it("확인한 뒤 쓰기 직전에 남길 사진이 휴지통으로 가면, 나머지도 넣지 않아야 한다", async () => {
    await makeGroups();
    const { DB } = await server.env();
    const racing = beforeBatch(DB, () =>
      DB.prepare("UPDATE photos SET deleted_at = '2026-12-01T00:00:00Z' WHERE id = 'photo-01'").run(),
    );
    const targets = ["photo-02", "photo-03"].map((id) => ({ id, after: { deleted_at: "2026-12-21T00:00:00Z" } }));

    await expect(changePhotos(racing, "trash", targets, 2, undefined, "photo-01")).rejects.toMatchObject({
      code: "kept_photo_trashed",
    });
    expect(await trashed()).toEqual(["photo-01"]);
  });
});

describe("POST /photos/trash로 묶음을 정리하면서 RAW 짝도 함께 보냈을 때", () => {
  const trashKeeping = (photo_ids: string[], keep_photo_id: string, change_id: string = crypto.randomUUID()) =>
    server.request("POST", "/photos/trash", { photo_ids, keep_photo_id, confirmed_count: photo_ids.length, change_id });
  const trashed = async () =>
    (await server.readAll("/photos/trash")).pages.flat().map(({ id }: Json) => id as string).sort();

  /**
   * 묶음에는 RAW와 JPEG 중 표지 한 장만 들어간다(앱 SimilarUploader). photo-01(남길 사진)과 photo-11, photo-02와 photo-12,
   * photo-05(묶음 밖)와 photo-15가 같은 칸이다.
   */
  async function makeGroupWithPairs() {
    const { DB } = await server.env();
    await DB.batch([
      DB.prepare("INSERT INTO similar_groups (id, stacked, cover_photo_id) VALUES ('group-a', 1, 'photo-01')"),
      DB.prepare(
        `INSERT INTO similar_members VALUES ('group-a', 'photo-01', 0, 1), ('group-a', 'photo-02', 0.1, 0), ('group-a', 'photo-03', 0.2, 0)`,
      ),
      DB.prepare(
        `UPDATE photos SET bundle_id = CASE id WHEN 'photo-01' THEN 'b-keep' WHEN 'photo-11' THEN 'b-keep'
           WHEN 'photo-02' THEN 'b-two' WHEN 'photo-12' THEN 'b-two' WHEN 'photo-05' THEN 'b-out' WHEN 'photo-15' THEN 'b-out' END
         WHERE id IN ('photo-01', 'photo-11', 'photo-02', 'photo-12', 'photo-05', 'photo-15')`,
      ),
    ]);
  }

  it("지울 사진의 짝이면, 한 요청에서 묶음 구성원과 함께 휴지통에 넣어야 한다", async () => {
    await makeGroupWithPairs();
    const { status, body } = await trashKeeping(["photo-02", "photo-12", "photo-03"], "photo-01");

    expect([status, body.changed_count]).toEqual([200, 3]);
    expect(await trashed()).toEqual(["photo-02", "photo-03", "photo-12"]);
  });

  it("남길 사진의 짝이 지울 목록에 있으면, 아무것도 넣지 않고 409 not_in_group으로 그 짝을 알려야 한다", async () => {
    await makeGroupWithPairs();

    expect(await trashKeeping(["photo-02", "photo-11"], "photo-01")).toEqual({
      status: 409,
      body: { error: "not_in_group", photo_ids: ["photo-11"] },
    });
    expect(await trashed()).toEqual([]);
  });

  it("남길 사진의 짝이 묶음 구성원이어도, 지울 목록에 있으면 409여야 한다", async () => {
    await makeGroupWithPairs();
    const { DB } = await server.env();
    await DB.prepare("INSERT INTO similar_members VALUES ('group-a', 'photo-11', 0.05, 0)").run();

    expect((await trashKeeping(["photo-11"], "photo-01")).body).toEqual({ error: "not_in_group", photo_ids: ["photo-11"] });
    expect(await trashed()).toEqual([]);
  });

  it("묶음과 상관없는 사진의 짝이면, 아무것도 넣지 않고 409 not_in_group이어야 한다", async () => {
    await makeGroupWithPairs();

    expect(await trashKeeping(["photo-02", "photo-15"], "photo-01")).toEqual({
      status: 409,
      body: { error: "not_in_group", photo_ids: ["photo-15"] },
    });
    expect(await trashed()).toEqual([]);
  });

  it("짝까지 넣은 요청을 되돌리면, 짝도 함께 휴지통에서 나와야 한다", async () => {
    await makeGroupWithPairs();
    const { body } = await trashKeeping(["photo-02", "photo-12"], "photo-01");
    const undone = await server.request("POST", `/changes/${body.change_id}/undo`, { confirmed_count: 2 });

    expect([undone.status, undone.body.changed_count]).toEqual([200, 2]);
    expect(await trashed()).toEqual([]);
  });

  it("같은 change_id로 다시 보내면, 처음 답을 주고 두 번 넣지 않아야 한다", async () => {
    await makeGroupWithPairs();
    const changeId = crypto.randomUUID();
    const first = await trashKeeping(["photo-02", "photo-12"], "photo-01", changeId);
    const again = await trashKeeping(["photo-02", "photo-12"], "photo-01", changeId);

    expect([first.status, again.status]).toEqual([200, 200]);
    expect([again.body.change_id, again.body.changed_count]).toEqual([changeId, 2]);
    const { DB } = await server.env();
    const rows = await DB.prepare("SELECT photo_id FROM photo_changes WHERE change_id = ? ORDER BY photo_id").bind(changeId).all();
    expect(rows.results.map(({ photo_id }) => photo_id)).toEqual(["photo-02", "photo-12"]);
  });

  it("확인한 뒤 쓰기 직전에 다시 계산해 짝의 구성원이 묶음에서 빠지면, 아무것도 넣지 않아야 한다", async () => {
    await makeGroupWithPairs();
    const { DB } = await server.env();
    const racing = beforeBatch(DB, () => DB.prepare("DELETE FROM similar_members WHERE photo_id = 'photo-02'").run());
    const targets = ["photo-03", "photo-12"].map((id) => ({ id, after: { deleted_at: "2026-12-21T00:00:00Z" } }));

    // 확인과 쓰기가 같은 batch라, 끼어든 재계산 뒤의 묶음으로 둘 다 본다.
    await expect(changePhotos(racing, "trash", targets, 2, undefined, "photo-01")).rejects.toMatchObject({
      code: "not_in_group",
    });
    expect(await trashed()).toEqual([]);
  });
});

describe("POST /photos/trash로 비슷한 사진 묶음 여러 개를 한 번에 정리할 때(kept_groups)", () => {
  type Group = { group_id: string; keep_photo_id?: string | null; photo_ids: string[] };
  const trashGroups = (kept_groups: Group[], extra: Json = {}, change_id: string = crypto.randomUUID()) => {
    const photo_ids = kept_groups.flatMap(({ photo_ids }) => photo_ids);
    return server.request("POST", "/photos/trash", { photo_ids, kept_groups, confirmed_count: photo_ids.length, change_id, ...extra });
  };
  const trashed = async () =>
    (await server.readAll("/photos/trash")).pages.flat().map(({ id }: Json) => id as string).sort();

  /** group-a는 photo-01을, group-b는 photo-04를 남긴다. */
  async function makeGroups() {
    const { DB } = await server.env();
    await DB.batch([
      DB.prepare(
        "INSERT INTO similar_groups (id, stacked, cover_photo_id) VALUES ('group-a', 1, 'photo-01'), ('group-b', 1, 'photo-04')",
      ),
      DB.prepare(
        `INSERT INTO similar_members VALUES ('group-a', 'photo-01', 0, 1), ('group-a', 'photo-02', 0.1, 0),
           ('group-a', 'photo-03', 0.2, 0), ('group-b', 'photo-04', 0, 1), ('group-b', 'photo-05', 0.1, 0)`,
      ),
    ]);
  }
  const BOTH: Group[] = [
    { group_id: "group-a", keep_photo_id: "photo-01", photo_ids: ["photo-02", "photo-03"] },
    { group_id: "group-b", keep_photo_id: "photo-04", photo_ids: ["photo-05"] },
  ];

  it("묶음마다 남길 사진이 있으면, 나머지를 기록 하나로 넣고 한 번에 되돌려야 한다", async () => {
    await makeGroups();
    const { status, body } = await trashGroups(BOTH);

    expect([status, body.changed_count]).toEqual([200, 3]);
    expect(await trashed()).toEqual(["photo-02", "photo-03", "photo-05"]);
    const undone = await server.request("POST", `/changes/${body.change_id}/undo`, { confirmed_count: 3 });
    expect([undone.status, undone.body.changed_count]).toEqual([200, 3]);
    expect(await trashed()).toEqual([]);
  });

  it("남길 사진을 null로 적은 묶음은, 남길 사진까지 모두 넣어야 한다", async () => {
    await makeGroups();
    const { status } = await trashGroups([
      { group_id: "group-a", keep_photo_id: null, photo_ids: ["photo-01", "photo-02", "photo-03"] },
      BOTH[1]!,
    ]);

    expect(status).toBe(200);
    expect(await trashed()).toEqual(["photo-01", "photo-02", "photo-03", "photo-05"]);
  });

  it("남길 사진을 적지 않은 묶음이 있으면, 빠뜨린 것인지 몰라 400이어야 한다", async () => {
    await makeGroups();
    const { status, body } = await trashGroups([{ group_id: "group-a", photo_ids: ["photo-02"] }, BOTH[1]!]);

    expect([status, body.error]).toEqual([400, "invalid_body"]);
    expect(await trashed()).toEqual([]);
  });

  it("keep_photo_id와 kept_groups를 같이 보내면, 400이어야 한다", async () => {
    await makeGroups();
    const { status } = await trashGroups(BOTH, { keep_photo_id: "photo-01" });

    expect(status).toBe(400);
    expect(await trashed()).toEqual([]);
  });

  it("같은 사진이 두 묶음에 있거나 묶음의 사진이 지울 목록과 다르면, 400이어야 한다", async () => {
    await makeGroups();
    const twice = await server.request("POST", "/photos/trash", {
      photo_ids: ["photo-02", "photo-05"],
      kept_groups: [
        { group_id: "group-a", keep_photo_id: "photo-01", photo_ids: ["photo-02", "photo-05"] },
        { group_id: "group-b", keep_photo_id: "photo-04", photo_ids: ["photo-05"] },
      ],
      confirmed_count: 2,
    });
    const missing = await trashGroups(BOTH, { photo_ids: ["photo-02", "photo-03"], confirmed_count: 2 });

    expect([twice.status, missing.status]).toEqual([400, 400]);
    expect(await trashed()).toEqual([]);
  });

  it("한 묶음의 남길 사진이 다른 묶음의 지울 사진이면, 400이어야 한다", async () => {
    await makeGroups();
    const { status } = await trashGroups([
      { group_id: "group-a", keep_photo_id: "photo-01", photo_ids: ["photo-02"] },
      { group_id: "group-b", keep_photo_id: null, photo_ids: ["photo-01"] },
    ]);

    expect(status).toBe(400);
    expect(await trashed()).toEqual([]);
  });

  it("한 묶음의 남길 사진의 RAW 짝이 다른 묶음의 지울 사진이면, 하나도 넣지 않고 409 not_in_group이어야 한다", async () => {
    await makeGroups();
    const { DB } = await server.env();
    await DB.batch([
      DB.prepare("INSERT INTO similar_members VALUES ('group-a', 'photo-12', 0.3, 0)"),
      DB.prepare("UPDATE photos SET bundle_id = 'b-keep' WHERE id IN ('photo-04', 'photo-12')"),
    ]);

    expect(
      await trashGroups([
        { group_id: "group-a", keep_photo_id: "photo-01", photo_ids: ["photo-02", "photo-12"] },
        { group_id: "group-b", keep_photo_id: "photo-04", photo_ids: ["photo-05"] },
      ]),
    ).toEqual({ status: 409, body: { error: "not_in_group", photo_ids: ["photo-12"] } });
    expect(await trashed()).toEqual([]);
  });

  it("사진이 적은 묶음의 구성원이 아니면, 남길 사진이 null이어도 하나도 넣지 않고 409 not_in_group이어야 한다", async () => {
    await makeGroups();

    expect(
      await trashGroups([
        { group_id: "group-a", keep_photo_id: "photo-01", photo_ids: ["photo-02"] },
        { group_id: "group-b", keep_photo_id: null, photo_ids: ["photo-03", "photo-05"] },
      ]),
    ).toEqual({ status: 409, body: { error: "not_in_group", photo_ids: ["photo-03"] } });
    // 남길 사진은 그 묶음의 것이어야 한다.
    expect((await trashGroups([{ group_id: "group-b", keep_photo_id: "photo-01", photo_ids: ["photo-05"] }])).body.error).toBe(
      "not_in_group",
    );
    expect(await trashed()).toEqual([]);
  });

  it("한 묶음의 남길 사진이 이미 휴지통에 있으면, 다른 묶음까지 하나도 넣지 않고 409 kept_photo_trashed여야 한다", async () => {
    await makeGroups();
    await server.request("POST", "/photos/trash", { photo_ids: ["photo-04"] });

    expect(await trashGroups(BOTH)).toEqual({ status: 409, body: { error: "kept_photo_trashed", photo_ids: ["photo-04"] } });
    expect(await trashed()).toEqual(["photo-04"]);
  });

  it("확인한 뒤 쓰기 직전에 한 묶음의 남길 사진이 휴지통으로 가면, 다른 묶음도 넣지 않아야 한다", async () => {
    await makeGroups();
    const { DB } = await server.env();
    const racing = beforeBatch(DB, () =>
      DB.prepare("UPDATE photos SET deleted_at = '2026-12-01T00:00:00Z' WHERE id = 'photo-04'").run(),
    );
    const targets = ["photo-02", "photo-05"].map((id) => ({ id, after: { deleted_at: "2026-12-21T00:00:00Z" } }));
    const groups = [
      { group: "group-a", keep: "photo-01", ids: ["photo-02"] },
      { group: "group-b", keep: "photo-04", ids: ["photo-05"] },
    ];

    await expect(changePhotos(racing, "trash", targets, 2, undefined, groups)).rejects.toMatchObject({
      code: "kept_photo_trashed",
    });
    expect(await trashed()).toEqual(["photo-04"]);
  });
});

describe("POST /changes/:id/undo", () => {
  const undo = (changeId: string, confirmed_count?: number) =>
    server.request("POST", `/changes/${changeId}/undo`, { confirmed_count });
  const ids = ["photo-01", "photo-02", "photo-03"];

  it("여러 장을 옮긴 뒤 되돌렸을 때, 모두 원래 폴더로 돌아가고 바꾸기 전 값이 기록에 남아야 한다", async () => {
    const { body } = await move(ids, "folder-keep");
    expect(await idsIn("folder-inbox")).toHaveLength(7);

    expect((await undo(body.change_id, 3)).body.changed_count).toBe(3);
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
    await undo(body.change_id, 3);

    expect(await idsIn("folder-inbox")).toHaveLength(10);
  });

  it("그 뒤에 같은 값을 또 바꾼 사진이 있을 때, 아무것도 바꾸지 않고 어떤 사진인지 알려야 한다", async () => {
    const first = await move(ids, "folder-keep");
    const second = await move(["photo-02"], "folder-archive");

    expect(await undo(first.body.change_id, 3)).toEqual({
      status: 409,
      body: { error: "changed_later", photo_ids: ["photo-02"] },
    });
    expect((await photo("photo-01")).folder_id).toBe("folder-keep");
    expect((await photo("photo-02")).folder_id).toBe("folder-archive");

    expect((await undo(second.body.change_id)).status).toBe(200);
    expect((await undo(first.body.change_id, 3)).status).toBe(200);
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

  it("긴 장소 이름을 쓰거나 지운 뒤 되돌렸을 때, 바꾸기 전 이름으로 돌아가고 짧은 이름은 그대로여야 한다", async () => {
    // photo-29는 이름이 있고, photo-02는 위치만 있고 이름이 없다.
    const before = [await photo("photo-29"), await photo("photo-02")];
    expect(before.map(({ place_detail }) => place_detail)).toEqual(["애월읍 · 제주", null]);
    const { body } = await edit(
      [
        { id: "photo-29", set: { place_detail: null } },
        { id: "photo-02", set: { place_detail: "소공동 · 서울" } },
      ],
      2,
    );
    expect(body.photos.map(({ place_name, place_detail }: Json) => [place_name, place_detail])).toEqual([
      ["애월", null],
      [null, "소공동 · 서울"],
    ]);

    expect((await undo(body.change_id, 2)).status).toBe(200);
    expect([await photo("photo-29"), await photo("photo-02")]).toStrictEqual(before);
  });

  it("긴 장소 이름을 나중에 또 바꿨을 때, 되돌리지 않고 그 사진을 알려야 한다", async () => {
    const first = await edit([{ id: "photo-29", set: { place_detail: "한림읍 · 제주" } }]);
    await edit([{ id: "photo-29", set: { place_detail: "구좌읍 · 제주" } }]);

    expect(await undo(first.body.change_id)).toEqual({
      status: 409,
      body: { error: "changed_later", photo_ids: ["photo-29"] },
    });
    expect((await photo("photo-29")).place_detail).toBe("구좌읍 · 제주");
  });

  it("이미 되돌렸거나 없는 작업일 때, 각각 다른 에러로 알려야 한다", async () => {
    const { body } = await move(["photo-01"], "folder-keep");
    await undo(body.change_id);

    expect(await undo(body.change_id)).toEqual({ status: 409, body: { error: "already_undone" } });
    expect((await undo("none")).status).toBe(404);
  });

  it.each([undefined, 1, 2, 4])("세 장인데 확인한 장 수가 %s일 때, 아무것도 되돌리지 않고 실제 장 수를 알려야 한다", async (count) => {
    const { body } = await move(ids, "folder-keep");

    expect(await undo(body.change_id, count)).toEqual({
      status: 409,
      body: { error: "confirmation_required", target_count: 3 },
    });
    expect(await idsIn("folder-inbox")).toHaveLength(7);
    // 거절된 요청이 작업을 되돌린 것으로 표시하지 않아서, 맞는 장 수로 다시 보내면 된다.
    expect((await undo(body.change_id, 3)).status).toBe(200);
    expect(await idsIn("folder-inbox")).toHaveLength(10);
  });

  it("본문 형식이 application/json이 아니거나 본문이 없을 때, 되돌리지 않고 거절해야 한다", async () => {
    const { body } = await move(["photo-01"], "folder-keep");
    const path = `/changes/${body.change_id}/undo`;
    const plain = await server.fetch(path, { method: "POST", headers: { "content-type": "text/plain" }, body: "{}" });

    expect(plain.status).toBe(415);
    expect((await server.fetch(path, { method: "POST" })).status).toBe(415);
    expect((await server.request("POST", path)).status).toBe(400);
    expect((await photo("photo-01")).folder_id).toBe("folder-keep");
  });

  it("같은 작업의 되돌리기 두 개가 모두 쓰기 직전까지 왔을 때, 하나만 성공하고 나머지는 이미 되돌렸다고 답해야 한다", async () => {
    const { body } = await move(ids, "folder-keep");
    const bothArrived = Promise.withResolvers<void>();
    let arrived = 0;
    const db = beforeBatch((await server.env()).DB, () => {
      if (++arrived === 2) bothArrived.resolve();
      return bothArrived.promise;
    });
    const results = await Promise.allSettled([undoChange(db, body.change_id, 3), undoChange(db, body.change_id, 3)]);

    expect(results.filter(({ status }) => status === "fulfilled")).toHaveLength(1);
    expect(results.find(({ status }) => status === "rejected")).toMatchObject({ reason: { code: "already_undone" } });
    expect(await idsIn("folder-inbox")).toHaveLength(10);
  });

  it("되돌리기를 쓰기 직전에 한 장이 또 바뀌었을 때, 나중 수정이 남고 나머지도 되돌리지 않아야 한다", async () => {
    const { body } = await move(ids, "folder-keep");
    const db = beforeBatch((await server.env()).DB, () => move(["photo-02"], "folder-archive"));

    await expect(undoChange(db, body.change_id, 3)).rejects.toMatchObject({
      status: 409,
      code: "changed_later",
      detail: { photo_ids: ["photo-02"] },
    });
    expect((await Promise.all(ids.map(photo))).map(({ folder_id }) => folder_id)).toEqual([
      "folder-keep",
      "folder-archive",
      "folder-keep",
    ]);
  });

  it("휴지통을 되돌리기 직전에 다른 되돌리기와 새 휴지통이 끼어들었을 때, 새로 버린 상태가 남아야 한다", async () => {
    const trash = () => server.request("POST", "/photos/trash", { photo_ids: ["photo-01"] });
    const { body } = await trash();
    const db = beforeBatch((await server.env()).DB, async () => {
      await undo(body.change_id);
      await trash();
    });

    await expect(undoChange(db, body.change_id, 1)).rejects.toMatchObject({ code: "already_undone" });
    expect((await photo("photo-01")).deleted_at).not.toBeNull();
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
    expect((await undo(body.change_id, 5000)).body.changed_count).toBe(5000);
    expect(await idsIn("folder-archive")).toHaveLength(5008);
  });
});

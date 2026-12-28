import { describe, expect, it } from "vitest";
import { undoChange } from "../src/changes.ts";
import { emptyTrash } from "../src/jobs/purgeTrash.ts";
import { folders as folderRoutes } from "../src/routes/folders.ts";
import { callFolders, counting, interrupting } from "./dbSpy.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
const { request } = server;

const db = async () => (await server.env()).DB;
const sql = async (query: string, ...params: unknown[]) => (await db()).prepare(query).bind(...params).run();
const folderRows = async () =>
  (await (await db()).prepare("SELECT id, parent_id, name, sort_order, deleted_at, trash_change_id FROM folders ORDER BY id").all()).results;
const folderRow = async (id: string) => (await folderRows()).find((row) => row.id === id)!;
const photoRows = async () =>
  (await (await db()).prepare("SELECT id, folder_id, deleted_at, purge_requested_at FROM photos ORDER BY id").all<Json>()).results;
const photosIn = async (folderId: string) =>
  (await (await db()).prepare("SELECT id FROM photos WHERE folder_id = ? AND deleted_at IS NULL ORDER BY id").bind(folderId).all()).results.map(
    ({ id }) => id as string,
  );
const listedIds = async () => ((await request("GET", "/folders")).body.items as Json[]).map(({ id }) => id);
const trashList = async () => (await request("GET", "/folders/trash")).body.items as Json[];
const trashedPhotos = async () => (await server.readAll("/photos/trash")).pages.flat();

const counted = (photos: number, folders: number, change_id: string = crypto.randomUUID()) => ({
  change_id,
  confirmed_photo_count: photos,
  confirmed_folder_count: folders,
});
const trash = (id: string, photos: number, folders: number, change_id?: string) =>
  request("POST", `/folders/${id}/trash`, counted(photos, folders, change_id));
const restore = (id: string, photos: number, folders: number, change_id?: string) =>
  request("POST", `/folders/${id}/restore`, counted(photos, folders, change_id));
const clear = (id: string) => request("POST", `/folders/${id}/trash/clear`, {});
const undo = (changeId: string, confirmed_count?: number) => request("POST", `/changes/${changeId}/undo`, { confirmed_count });
const create = async (name: string, parent_id: string | null) => (await request("POST", "/folders", { name, parent_id })).body.id as string;

/** `photo-01`을 본뜬 사진을 기록 없이 `n`장 `folderId`에 더한다(폴더째 올린 것과 같다). */
const addPhotos = (n: number, prefix: string, folderId: string) =>
  sql(
    `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?1)
     INSERT INTO photos (id, folder_id, sha256, r2_key, thumb_sm_key, thumb_lg_key, mime, bytes, width, height, kind,
       favorite, taken_at_original, tz_offset, source, file_name, imported_at)
     SELECT ?2 || '-' || i, ?3, ?2 || '-' || i, 'o/' || ?2 || i, 's/' || ?2 || i, 'l/' || ?2 || i, mime, bytes, width,
       height, kind, favorite, taken_at_original, tz_offset, source, file_name, imported_at
     FROM n, photos p WHERE p.id = 'photo-01'`,
    n,
    prefix,
    folderId,
  );

/** 목데이터에는 파일이 없다. 지우기가 원본을 찾도록 R2에 넣는다(test/purge.test.ts). */
async function storeFiles(ids: string[]) {
  const { DB, BUCKET } = await server.env();
  for (const id of ids) {
    const photo = (await DB.prepare("SELECT * FROM photos WHERE id = ?").bind(id).first<Json>())!;
    for (const key of [photo.r2_key, photo.thumb_sm_key, photo.thumb_lg_key]) await BUCKET.put(key, id);
  }
}

const HOUR = 60 * 60 * 1000;

// 시드: 여행 / 2026.10 제주(사진 4장) / 1일차(12장), 2일차(11장). 여행에 바로 든 사진은 없다.
const JEJU_PHOTOS = 27;
const JEJU_FOLDERS = 3;

describe("POST /folders/:id/trash", () => {
  it("하위 폴더가 있는 폴더를 버릴 때, 폴더 전부와 사진 전부가 휴지통에 폴더 한 칸으로 들어야 한다", async () => {
    const inside = [...(await photosIn("folder-jeju")), ...(await photosIn("folder-jeju-day1")), ...(await photosIn("folder-jeju-day2"))];

    const { status, body } = await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);

    expect(status).toBe(200);
    expect(body).toEqual({ change_id: expect.any(String), folder_id: "folder-jeju", photo_count: JEJU_PHOTOS, folder_count: JEJU_FOLDERS });
    expect(await listedIds()).not.toEqual(expect.arrayContaining(["folder-jeju"]));
    expect(await listedIds()).not.toContain("folder-jeju-day1");
    // 자리와 이름은 그대로라 복구하면 원래 모양이다.
    expect(await folderRow("folder-jeju-day1")).toMatchObject({ parent_id: "folder-jeju", name: "1일차", trash_change_id: body.change_id });
    expect(await trashList()).toEqual([
      {
        id: "folder-jeju",
        name: "2026.10 제주",
        parent_id: "folder-travel",
        deleted_at: expect.any(String),
        change_id: body.change_id,
        folder_count: JEJU_FOLDERS,
        photo_count: JEJU_PHOTOS,
      },
    ]);
    const trashed = (await trashedPhotos()).filter(({ trash_folder_id }) => trash_folder_id === "folder-jeju");
    expect(trashed.map(({ id }) => id).sort()).toEqual(inside.sort());
  });

  it("먼저 휴지통에 있던 사진은 폴더 칸에 넣지 않고 낱장으로 두어야 한다", async () => {
    const [early] = await photosIn("folder-jeju-day1");
    await request("POST", "/photos/trash", { photo_ids: [early] });

    expect((await trash("folder-jeju", JEJU_PHOTOS - 1, JEJU_FOLDERS)).body.photo_count).toBe(JEJU_PHOTOS - 1);

    const photo = (await trashedPhotos()).find(({ id }) => id === early)!;
    expect(photo.trash_folder_id).toBeNull();
    expect((await trashList())[0]!.photo_count).toBe(JEJU_PHOTOS - 1);
  });

  it("먼저 따로 버린 하위 폴더는 자기 칸으로 남아야 한다", async () => {
    const day1 = await trash("folder-jeju-day1", 12, 1);

    expect((await trash("folder-jeju", 15, 2)).body.folder_count).toBe(2);

    expect((await trashList()).map(({ id, photo_count }) => [id, photo_count]).sort()).toEqual([
      ["folder-jeju", 15],
      ["folder-jeju-day1", 12],
    ]);
    expect((await folderRow("folder-jeju-day1")).trash_change_id).toBe(day1.body.change_id);
  });

  it("확인한 수와 지금 수가 다를 때, 아무것도 바꾸지 않고 지금 수를 주어야 한다", async () => {
    const before = [await folderRows(), await photoRows()];

    expect(await trash("folder-jeju", JEJU_PHOTOS, 2)).toEqual({
      status: 409,
      body: { error: "confirmation_required", photo_count: JEJU_PHOTOS, folder_count: JEJU_FOLDERS },
    });
    expect([await folderRows(), await photoRows()]).toEqual(before);
  });

  it("받은 편지함, 없는 폴더, 지운 폴더는 버릴 수 없어야 한다", async () => {
    expect(await trash("folder-inbox", 0, 1)).toEqual({ status: 400, body: { error: "folder_not_removable" } });
    expect(await trash("folder-none", 0, 1)).toEqual({ status: 404, body: { error: "folder_not_found", folder_ids: ["folder-none"] } });
    await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    expect(await trash("folder-jeju-day1", 0, 1)).toMatchObject({ status: 404, body: { error: "folder_not_found" } });
  });

  it("같은 change_id로 다시 보낼 때, 다시 버리지 않고 처음 답을 주어야 한다", async () => {
    const changeId = crypto.randomUUID();
    const first = await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS, changeId);

    expect(await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS, changeId)).toEqual({
      status: 200,
      body: { ...first.body, replayed: true, undone: false },
    });
  });

  it("되돌릴 때, 폴더와 사진이 모두 버리기 전으로 돌아와야 한다", async () => {
    const before = [await folderRows(), await photoRows()];
    const trashed = await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);

    expect((await undo(trashed.body.change_id, JEJU_PHOTOS)).status).toBe(200);

    expect([await folderRows(), await photoRows()]).toEqual(before);
    expect(await trashList()).toEqual([]);
  });

  it("계획 뒤 쓰기 전에 사진이 옮겨 오면, 아무것도 바꾸지 않고 새 수를 주어야 한다", async () => {
    const [moved] = await photosIn("folder-archive");
    const database = interrupting(await db(), "SELECT f.* FROM subtree", () =>
      request("PATCH", "/photos", { photos: [{ id: moved, set: { folder_id: "folder-jeju-day2" } }] }),
    );

    const response = await callFolders(database, "/folder-jeju/trash", counted(JEJU_PHOTOS, JEJU_FOLDERS));

    expect(response).toEqual({
      status: 409,
      body: { error: "confirmation_required", photo_count: JEJU_PHOTOS + 1, folder_count: JEJU_FOLDERS },
    });
    expect(await trashList()).toEqual([]);
    expect(await listedIds()).toContain("folder-jeju");
  });

  it("계획 뒤 쓰기 전에 다른 기기가 안쪽 폴더 이름을 바꾸면, 다시 계획해 바뀐 이름으로 버려야 한다", async () => {
    const database = interrupting(await db(), "SELECT f.* FROM subtree", () =>
      request("PATCH", "/folders/folder-jeju-day1", { name: "첫날" }),
    );

    expect((await callFolders(database, "/folder-jeju/trash", counted(JEJU_PHOTOS, JEJU_FOLDERS))).status).toBe(200);

    expect(await folderRow("folder-jeju-day1")).toMatchObject({ name: "첫날", deleted_at: expect.any(String) });
  });

  it("버리는 중인 사진이 든 폴더는 버리지 않고 409 photo_purging이어야 한다", async () => {
    const [locked] = await photosIn("folder-jeju-day2");
    await sql("UPDATE photos SET purge_run_id = 'run-1', purge_attempted_at = '2026-12-29T00:00:00Z' WHERE id = ?", locked);
    const before = [await folderRows(), await photoRows()];

    expect(await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS)).toEqual({ status: 409, body: { error: "photo_purging", photo_ids: [locked] } });
    expect([await folderRows(), await photoRows()]).toEqual(before);
  });

  it("버리고 복구하고 다시 버린 뒤 처음 버리기를 되돌리면, 되돌리지 않아야 한다", async () => {
    const first = await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    await restore("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    const again = await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    const before = [await folderRows(), await photoRows()];

    expect(await undo(first.body.change_id, JEJU_PHOTOS)).toMatchObject({ status: 409, body: { error: "changed_later" } });

    expect([await folderRows(), await photoRows()]).toEqual(before);
    expect(await trashList()).toEqual([expect.objectContaining({ id: "folder-jeju", change_id: again.body.change_id })]);
  });

  it("아래 폴더를 버린 뒤 위 폴더도 버렸으면, 아래 버리기를 되돌리지 않아야 한다", async () => {
    const day1 = await trash("folder-jeju-day1", 12, 1);
    await trash("folder-jeju", 15, 2);
    const before = [await folderRows(), await photoRows()];

    expect(await undo(day1.body.change_id, 12)).toMatchObject({ status: 409, body: { error: "changed_later" } });

    expect([await folderRows(), await photoRows()]).toEqual(before);
  });
});

describe("POST /folders/:id/restore", () => {
  it("버린 폴더 칸을 복구할 때, 원래 자리와 순서, 하위 폴더, 사진이 모두 돌아와야 한다", async () => {
    const before = [await folderRows(), await photoRows()];
    await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);

    const { status, body } = await restore("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);

    expect(status).toBe(200);
    expect(body).toEqual({
      change_id: expect.any(String),
      folder_id: "folder-jeju",
      photo_count: JEJU_PHOTOS,
      folder_count: JEJU_FOLDERS,
      parent_id: "folder-travel",
      name: "2026.10 제주",
      purged_count: 0,
    });
    expect([await folderRows(), await photoRows()]).toEqual(before);
    expect(await trashList()).toEqual([]);
  });

  it("버리기 전부터 휴지통에 있던 사진과 하나씩 꺼낸 사진은 건드리지 않아야 한다", async () => {
    const [early, single, ...rest] = await photosIn("folder-jeju-day1");
    await request("POST", "/photos/trash", { photo_ids: [early] });
    await trash("folder-jeju", JEJU_PHOTOS - 1, JEJU_FOLDERS);
    // 하나만 꺼내면 살아 있는 가장 가까운 위(여행)로 간다.
    await request("POST", "/photos/restore", { photo_ids: [single] });
    expect(await photosIn("folder-travel")).toEqual([single]);

    expect((await restore("folder-jeju", JEJU_PHOTOS - 2, JEJU_FOLDERS)).body.photo_count).toBe(JEJU_PHOTOS - 2);

    expect(await photosIn("folder-jeju-day1")).toEqual(rest);
    expect(await photosIn("folder-travel")).toEqual([single]);
    expect((await trashedPhotos()).map(({ id }) => id)).toEqual([early]);
  });

  it("그 자리에 같은 이름을 새로 만들었을 때, 묻지 않고 번호를 붙여야 한다", async () => {
    await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    const made = await create("2026.10 제주", "folder-travel");

    expect((await restore("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS)).body.name).toBe("2026.10 제주 (2)");

    expect(await folderRow("folder-jeju")).toMatchObject({ parent_id: "folder-travel", name: "2026.10 제주 (2)", deleted_at: null });
    expect(await folderRow(made)).toMatchObject({ name: "2026.10 제주" });
  });

  it("원래 위 폴더를 폴더만 지웠을 때, 살아 있는 가장 가까운 위가 없으면 맨 위의 맨 뒤로 가야 한다", async () => {
    await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    await request("POST", "/folders/folder-travel/remove", counted(0, 0));
    const top = (await folderRows()).filter(({ parent_id, deleted_at }) => parent_id === null && deleted_at === null);

    const { body } = await restore("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);

    expect(body).toMatchObject({ parent_id: null, name: "2026.10 제주" });
    const order = (await folderRow("folder-jeju")).sort_order as number;
    expect(order).toBeGreaterThan(Math.max(...top.map(({ sort_order }) => sort_order as number)));
    expect(await folderRow("folder-jeju-day1")).toMatchObject({ parent_id: "folder-jeju", deleted_at: null });
  });

  it("원래 위 폴더가 다른 칸으로 휴지통에 있을 때, 그 위의 살아 있는 폴더로 가야 한다", async () => {
    await trash("folder-jeju-day1", 12, 1);
    await trash("folder-jeju", 15, 2);

    expect((await restore("folder-jeju-day1", 12, 1)).body.parent_id).toBe("folder-travel");

    expect(await photosIn("folder-jeju-day1")).toHaveLength(12);
    // 제주 칸은 그대로 남아 따로 복구한다.
    expect((await trashList()).map(({ id }) => id)).toEqual(["folder-jeju"]);
  });

  it("칸의 맨 위 폴더가 아니면 404여야 한다", async () => {
    await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);

    expect(await restore("folder-jeju-day1", 12, 1)).toMatchObject({ status: 404, body: { error: "folder_not_found" } });
    expect(await restore("folder-keep", 0, 1)).toMatchObject({ status: 404 });
  });

  it("확인한 수와 지금 수가 다를 때, 아무것도 바꾸지 않고 지금 수를 주어야 한다", async () => {
    await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    const before = [await folderRows(), await photoRows()];

    expect(await restore("folder-jeju", JEJU_PHOTOS - 1, JEJU_FOLDERS)).toEqual({
      status: 409,
      body: { error: "confirmation_required", photo_count: JEJU_PHOTOS, folder_count: JEJU_FOLDERS },
    });
    expect([await folderRows(), await photoRows()]).toEqual(before);
  });

  it("되돌릴 때, 같은 칸으로 다시 휴지통에 들고 30일을 지금부터 세야 한다", async () => {
    const trashed = await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    await sql("UPDATE photos SET deleted_at = '2026-01-01T00:00:00Z' WHERE deleted_at IS NOT NULL");
    await sql("UPDATE folders SET deleted_at = '2026-01-01T00:00:00Z' WHERE deleted_at IS NOT NULL");
    const restored = await restore("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);

    expect((await undo(restored.body.change_id, JEJU_PHOTOS)).status).toBe(200);
    expect((await folderRows()).filter(({ deleted_at }) => deleted_at === "2026-01-01T00:00:00Z")).toEqual([]);

    expect(await trashList()).toEqual([expect.objectContaining({ id: "folder-jeju", change_id: trashed.body.change_id, photo_count: JEJU_PHOTOS })]);
    expect((await photoRows()).filter(({ deleted_at }) => deleted_at === "2026-01-01T00:00:00Z")).toEqual([]);
  });

  it("복구한 폴더에 그 뒤 하위 폴더를 만들었으면, 되돌리지 않고 그 폴더를 알려야 한다", async () => {
    await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    const restored = await restore("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    const made = await create("3일차", "folder-jeju");

    expect(await undo(restored.body.change_id, JEJU_PHOTOS)).toEqual({
      status: 409,
      body: { error: "changed_later", photo_ids: [], folder_ids: [made] },
    });
    expect((await folderRow("folder-jeju")).deleted_at).toBeNull();
  });

  it("복구한 폴더로 그 뒤 사진을 옮겨 왔으면, 되돌리지 않아야 한다", async () => {
    await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    const restored = await restore("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    const [moved] = await photosIn("folder-archive");
    await request("PATCH", "/photos", { photos: [{ id: moved, set: { folder_id: "folder-jeju-day2" } }] });

    expect(await undo(restored.body.change_id, JEJU_PHOTOS)).toMatchObject({
      status: 409,
      body: { error: "changed_later", folder_ids: ["folder-jeju-day2"] },
    });
    expect(await photosIn("folder-jeju-day2")).toContain(moved);
  });

  it("계획 뒤 쓰기 전에 들어갈 자리에 새 폴더가 생기면, 다시 계획해 그 뒤에 두어야 한다", async () => {
    await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    await request("POST", "/folders/folder-travel/remove", counted(0, 0));
    let made = "";
    const database = interrupting(await db(), "SELECT name FROM folders WHERE parent_id IS", async () => (made = await create("새 폴더", null)));

    expect((await callFolders(database, "/folder-jeju/restore", counted(JEJU_PHOTOS, JEJU_FOLDERS))).status).toBe(200);

    expect((await folderRow("folder-jeju")).sort_order as number).toBeGreaterThan((await folderRow(made)).sort_order as number);
  });

  it("계획 뒤 쓰기 전에 칸 안 폴더의 이름이 바뀌면, 다시 계획해 바뀐 이름으로 복구해야 한다", async () => {
    await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    const database = interrupting(await db(), "SELECT name FROM folders WHERE parent_id IS", () =>
      sql("UPDATE folders SET name = '첫날' WHERE id = 'folder-jeju-day1'"),
    );

    expect((await callFolders(database, "/folder-jeju/restore", counted(JEJU_PHOTOS, JEJU_FOLDERS))).status).toBe(200);

    expect(await folderRow("folder-jeju-day1")).toMatchObject({ name: "첫날", deleted_at: null });
  });
});

describe("비우기와 복구가 겹칠 때", () => {
  it("비우기를 요청한 뒤 24시간 안에 복구하면, 요청이 취소되고 24시간 뒤 다시 보낸 비우기가 지우지 않아야 한다", async () => {
    await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    const photos = (await trashedPhotos()).map(({ id, deleted_at }) => ({ id, deleted_at }));
    await storeFiles(photos.map(({ id }) => id));
    const env = await server.env();
    const now = Date.now();
    const asked = await emptyTrash(env, photos, photos.length, { clock: () => now });
    expect(asked).toMatchObject({ requested_count: JEJU_PHOTOS, purged_photo_ids: [] });

    expect((await restore("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS)).status).toBe(200);
    expect((await photoRows()).filter(({ purge_requested_at }) => purge_requested_at !== null)).toEqual([]);

    await expect(emptyTrash(env, photos, photos.length, { clock: () => now + 25 * HOUR })).rejects.toMatchObject({
      status: 409,
      code: "not_in_trash",
    });
    expect(await photosIn("folder-jeju-day1")).toHaveLength(12);
    expect(await env.BUCKET.head(((await env.DB.prepare("SELECT r2_key FROM photos WHERE id = ?").bind(photos[0]!.id).first<Json>())!).r2_key)).not.toBeNull();
  });

  it("지우는 중인 사진이 있으면, 복구하지 않고 409 photo_purging이어야 한다", async () => {
    await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    const [locked] = (await trashedPhotos()).map(({ id }) => id);
    await sql("UPDATE photos SET purge_run_id = 'run-1', purge_attempted_at = '2026-12-29T00:00:00Z' WHERE id = ?", locked);
    const before = [await folderRows(), await photoRows()];

    expect(await restore("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS)).toEqual({ status: 409, body: { error: "photo_purging", photo_ids: [locked] } });
    expect([await folderRows(), await photoRows()]).toEqual(before);
  });

  it("복구를 계획한 뒤 쓰기 전에 비우기가 사진을 맡으면, 아무것도 바꾸지 않아야 한다", async () => {
    await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    const [locked] = (await trashedPhotos()).map(({ id }) => id);
    const before = [await folderRows(), await photoRows()];
    const database = interrupting(await db(), "SELECT name FROM folders WHERE parent_id IS", () =>
      sql("UPDATE photos SET purge_run_id = 'run-1', purge_attempted_at = '2026-12-29T00:00:00Z' WHERE id = ?", locked),
    );

    const response = await callFolders(database, "/folder-jeju/restore", counted(JEJU_PHOTOS, JEJU_FOLDERS));

    expect(response).toEqual({ status: 409, body: { error: "photo_purging", photo_ids: [locked] } });
    expect([await folderRows(), await photoRows()]).toEqual(before);
  });

  it("칸의 사진 일부를 완전히 지운 뒤 복구하면, 남은 사진과 폴더 모양이 돌아오고 지운 수를 알려야 한다", async () => {
    await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);
    const day2 = (await trashedPhotos()).filter(({ folder_id }) => folder_id === "folder-jeju-day2");
    await storeFiles(day2.map(({ id }) => id));
    const env = await server.env();
    const now = Date.now();
    const sent = day2.map(({ id, deleted_at }) => ({ id, deleted_at }));
    await emptyTrash(env, sent, sent.length, { clock: () => now });
    const purged = await emptyTrash(env, sent, sent.length, { clock: () => now + 25 * HOUR });
    expect(purged.purged_photo_ids).toHaveLength(11);

    const { body } = await restore("folder-jeju", 16, JEJU_FOLDERS);

    expect(body).toMatchObject({ photo_count: 16, purged_count: 11 });
    expect(await folderRow("folder-jeju-day2")).toMatchObject({ parent_id: "folder-jeju", deleted_at: null });
    expect(await photosIn("folder-jeju-day2")).toEqual([]);
  });
});

describe("POST /folders/:id/trash/clear", () => {
  it("사진이 남았으면 빼지 않고 남은 수를 주어야 한다", async () => {
    await trash("folder-jeju", JEJU_PHOTOS, JEJU_FOLDERS);

    expect(await clear("folder-jeju")).toEqual({ status: 409, body: { error: "trash_folder_not_empty", photo_count: JEJU_PHOTOS } });
    expect(await trashList()).toHaveLength(1);
  });

  it("사진이 남지 않았으면 칸을 빼고 폴더 줄은 지운 채 남겨야 한다", async () => {
    const id = await create("빈 폴더", null);
    const child = await create("안쪽", id);
    await trash(id, 0, 2);

    expect(await clear(id)).toEqual({ status: 200, body: { folder_id: id, cleared: true } });

    expect(await trashList()).toEqual([]);
    expect(await folderRow(child)).toMatchObject({ trash_change_id: null, deleted_at: expect.any(String) });
    expect(await clear(id)).toMatchObject({ status: 404 });
  });
});

/**
 * 사진 5,000장이 든 폴더로 한 번씩 재서 docs/CACHING.md에 적는다. 오래 걸려 평소에는 건너뛰고 `MEASURE_FOLDERS=1`일 때만 돈다.
 * 시간은 로컬 맥의 D1(SQLite)이라 실제 D1보다 빠르다. D1 한도(쿼리 30초, 쿼리당 바인드 100개)와 견줄 때는 가장 느린 문장을 본다.
 */
describe.skipIf(process.env.MEASURE_FOLDERS !== "1")("사진 5,000장 폴더", () => {
  it("폴더만 지우기, 휴지통으로, 복구와 각각의 되돌리기를 잰다", async () => {
    const id = await create("큰 폴더", "folder-travel");
    await addPhotos(5_000, "big", id);
    const measured: Record<string, Json> = {};
    const measure = async <T>(name: string, run: (database: D1Database) => Promise<T>): Promise<T> => {
      const { db: database, total } = counting(await db());
      const started = performance.now();
      const result = await run(database);
      measured[name] = { ...total, ms: Math.round(performance.now() - started) };
      return result;
    };
    const ok = (response: { status: number; body: Json }) => {
      expect(response.status, JSON.stringify(response.body)).toBe(200);
      return response.body;
    };

    const removed = ok(await measure("폴더만 지우기", (d) => callFolders(d, `/${id}/remove`, counted(5_000, 0))));
    await measure("폴더만 지우기 되돌리기", (d) => undoChange(d, removed.change_id, 5_000));
    const trashed = ok(await measure("휴지통으로", (d) => callFolders(d, `/${id}/trash`, counted(5_000, 1))));
    await measure("휴지통으로 되돌리기", (d) => undoChange(d, trashed.change_id, 5_000));
    ok(await callFolders(await db(), `/${id}/trash`, counted(5_000, 1)));
    await measure("휴지통의 폴더 칸 목록", async (d) => folderRoutes.request("/trash", {}, { DB: d }));
    const restored = ok(await measure("복구", (d) => callFolders(d, `/${id}/restore`, counted(5_000, 1))));
    await measure("복구 되돌리기", (d) => undoChange(d, restored.change_id, 5_000));

    console.log(`사진 5,000장 폴더: ${JSON.stringify(measured, null, 1)}`);
    expect(await trashList()).toEqual([expect.objectContaining({ id, photo_count: 5_000 })]);
  }, 300_000);
});

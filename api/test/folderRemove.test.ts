import { describe, expect, it } from "vitest";
import { undoChange } from "../src/changes.ts";
import { folders as folderRoutes } from "../src/routes/folders.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
const { request } = server;

const sql = async (query: string, ...params: unknown[]) => (await server.env()).DB.prepare(query).bind(...params).run();
const folderRows = async () =>
  (await (await server.env()).DB.prepare("SELECT id, parent_id, name, sort_order, deleted_at FROM folders ORDER BY id").all()).results;
const folderRow = async (id: string) => (await folderRows()).find((row) => row.id === id)!;
const photoFolders = async () =>
  Object.fromEntries(
    (await (await server.env()).DB.prepare("SELECT id, folder_id FROM photos ORDER BY id").all<{ id: string; folder_id: string }>()).results.map(
      ({ id, folder_id }) => [id, folder_id],
    ),
  );
const photosIn = async (folderId: string) =>
  (
    await (await server.env()).DB.prepare("SELECT id FROM photos WHERE folder_id = ? AND deleted_at IS NULL ORDER BY id").bind(folderId).all()
  ).results.map(({ id }) => id as string);
const listedIds = async () => ((await request("GET", "/folders")).body.items as Json[]).map(({ id }) => id);

const remove = (id: string, photos: number, folders: number, change_id: string = crypto.randomUUID()) =>
  request("POST", `/folders/${id}/remove`, { change_id, confirmed_photo_count: photos, confirmed_folder_count: folders });
const undo = (changeId: string, confirmed_count?: number) => request("POST", `/changes/${changeId}/undo`, { confirmed_count });
const create = async (name: string, parent_id: string | null) =>
  (await request("POST", "/folders", { name, parent_id })).body.id as string;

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

// 시드: 여행 / 2026.10 제주(사진 4장) / 1일차(12장), 2일차(11장). 맨 위에 받은 편지함, 아카이브(8장), 블로그 대기, 간직.
describe("POST /folders/:id/remove", () => {
  it("하위 폴더가 있는 폴더를 지울 때, 바로 든 사진과 바로 아래 폴더가 한 칸 위로 올라가고 그 폴더는 목록에서 빠져야 한다", async () => {
    const jejuPhotos = await photosIn("folder-jeju");
    const day1Photos = await photosIn("folder-jeju-day1");

    const { status, body } = await remove("folder-jeju", 4, 2);

    expect(status).toBe(200);
    expect(body).toEqual({
      change_id: expect.any(String),
      folder_id: "folder-jeju",
      photo_count: 4,
      folder_count: 2,
      parent_id: "folder-travel",
      photo_folder_id: "folder-travel",
    });
    expect(await listedIds()).not.toContain("folder-jeju");
    expect(await photosIn("folder-travel")).toEqual(jejuPhotos);
    expect(await photosIn("folder-jeju-day1")).toEqual(day1Photos);
    expect(await folderRow("folder-jeju-day1")).toMatchObject({ parent_id: "folder-travel", name: "1일차", deleted_at: null });
    expect(await folderRow("folder-jeju-day2")).toMatchObject({ parent_id: "folder-travel", name: "2일차", deleted_at: null });
    // 줄은 남는다. 휴지통 사진이 가리키고 되돌릴 때 쓴다.
    expect((await folderRow("folder-jeju")).deleted_at).not.toBeNull();
  });

  it("맨 위 폴더를 지울 때, 사진은 받은 편지함으로, 하위 폴더는 맨 위로 가야 한다", async () => {
    const archived = await photosIn("folder-archive");
    const inbox = await photosIn("folder-inbox");

    expect((await remove("folder-archive", 8, 0)).body).toMatchObject({ parent_id: null, photo_folder_id: "folder-inbox" });
    expect(await photosIn("folder-inbox")).toEqual([...inbox, ...archived].sort());

    expect((await remove("folder-travel", 0, 1)).body).toMatchObject({ photo_count: 0, folder_count: 1, parent_id: null });
    expect(await folderRow("folder-jeju")).toMatchObject({ parent_id: null, deleted_at: null });
  });

  it("올라갈 자리에 같은 이름이 있을 때, 비는 가장 작은 번호를 붙여야 한다", async () => {
    await create("1일차", "folder-travel");
    await create("1일차 (2)", "folder-travel");
    await create("2일차", "folder-travel");

    expect((await remove("folder-jeju", 4, 2)).status).toBe(200);

    expect(await folderRow("folder-jeju-day1")).toMatchObject({ parent_id: "folder-travel", name: "1일차 (3)" });
    expect(await folderRow("folder-jeju-day2")).toMatchObject({ parent_id: "folder-travel", name: "2일차 (2)" });
  });

  it("하위 폴더가 지우는 폴더와 같은 이름일 때, 그 이름 그대로 올라가야 한다", async () => {
    await create("2026.10 제주", "folder-jeju");

    expect((await remove("folder-jeju", 4, 3)).status).toBe(200);

    expect((await folderRows()).filter(({ parent_id, deleted_at }) => parent_id === "folder-travel" && deleted_at === null)).toEqual([
      expect.objectContaining({ name: "2026.10 제주" }),
      expect.objectContaining({ name: "1일차" }),
      expect.objectContaining({ name: "2일차" }),
    ]);
  });

  it("빈 폴더일 때, 0과 0으로 바로 지우고 되돌릴 수 있어야 한다", async () => {
    const id = await create("빈 폴더", null);

    const removed = await remove(id, 0, 0);

    expect(removed.body).toMatchObject({ photo_count: 0, folder_count: 0 });
    expect(await listedIds()).not.toContain(id);
    expect((await undo(removed.body.change_id)).status).toBe(200);
    expect(await listedIds()).toContain(id);
  });

  it("확인한 수와 지금 수가 다를 때, 아무것도 바꾸지 않고 지금 수를 주어야 한다", async () => {
    const before = [await folderRows(), await photoFolders()];

    expect(await remove("folder-jeju", 3, 2)).toEqual({
      status: 409,
      body: { error: "confirmation_required", photo_count: 4, folder_count: 2 },
    });
    expect(await remove("folder-jeju", 4, 1)).toMatchObject({ status: 409, body: { photo_count: 4, folder_count: 2 } });
    // 빈 폴더라고 본 뒤 다른 기기가 사진을 넣었다.
    const id = await create("빈 폴더", null);
    await request("PATCH", "/photos", { photos: [{ id: "photo-01", set: { folder_id: id } }] });
    expect(await remove(id, 0, 0)).toMatchObject({ status: 409, body: { photo_count: 1, folder_count: 0 } });
    expect(await listedIds()).toContain(id);
    expect((await folderRows()).filter(({ id: folder }) => folder !== id)).toEqual(before[0]);
  });

  it("휴지통에 있는 사진은 옮기지 않고 지운 폴더를 그대로 가리켜야 한다", async () => {
    const [trashed, ...rest] = await photosIn("folder-jeju");
    await request("POST", "/photos/trash", { photo_ids: [trashed] });

    expect((await remove("folder-jeju", 3, 2)).body.photo_count).toBe(3);

    expect((await photoFolders())[trashed!]).toBe("folder-jeju");
    expect(await photosIn("folder-travel")).toEqual(rest);
  });

  it("받은 편지함, 없는 폴더, 지운 폴더는 지울 수 없어야 한다", async () => {
    expect(await remove("folder-inbox", 10, 0)).toEqual({ status: 400, body: { error: "folder_not_removable" } });
    expect(await remove("folder-none", 0, 0)).toEqual({ status: 404, body: { error: "folder_not_found", folder_ids: ["folder-none"] } });
    await remove("folder-jeju-day2", 11, 0);
    expect(await remove("folder-jeju-day2", 0, 0)).toMatchObject({ status: 404, body: { error: "folder_not_found" } });
  });

  it("같은 change_id로 다시 보낼 때, 다시 지우지 않고 처음 답을 주어야 한다", async () => {
    const changeId = crypto.randomUUID();
    const first = await remove("folder-jeju", 4, 2, changeId);
    const rows = await folderRows();

    expect(await remove("folder-jeju", 4, 2, changeId)).toEqual({ status: 200, body: { ...first.body, replayed: true, undone: false } });
    expect(await folderRows()).toEqual(rows);
    expect(await remove("folder-keep", 6, 0, changeId)).toMatchObject({ status: 409, body: { error: "change_id_reused" } });
  });
});

describe("폴더만 지우기를 되돌릴 때", () => {
  it("폴더, 하위 폴더의 자리와 이름, 사진의 자리가 원래대로여야 한다", async () => {
    await create("1일차", "folder-travel");
    const before = [await folderRows(), await photoFolders()];
    const removed = await remove("folder-jeju", 4, 2);

    expect(await undo(removed.body.change_id)).toMatchObject({ status: 409, body: { error: "confirmation_required", target_count: 4 } });
    const undone = await undo(removed.body.change_id, 4);

    expect(undone.status).toBe(200);
    expect(undone.body.photos).toHaveLength(4);
    expect([await folderRows(), await photoFolders()]).toEqual(before);
    expect(await listedIds()).toContain("folder-jeju");
  });

  it("그사이 옮긴 사진이 있을 때, 아무것도 되돌리지 않고 그 사진을 알려야 한다", async () => {
    const [moved] = await photosIn("folder-jeju");
    const removed = await remove("folder-jeju", 4, 2);
    await request("PATCH", "/photos", { photos: [{ id: moved, set: { folder_id: "folder-keep" } }] });
    const rows = await folderRows();

    expect(await undo(removed.body.change_id, 4)).toEqual({ status: 409, body: { error: "changed_later", photo_ids: [moved] } });
    expect(await folderRows()).toEqual(rows);
  });

  it("그사이 올라간 하위 폴더의 이름을 바꿨을 때, 아무것도 되돌리지 않고 그 폴더를 알려야 한다", async () => {
    const removed = await remove("folder-jeju", 4, 2);
    await request("PATCH", "/folders/folder-jeju-day1", { name: "첫날" });
    const before = [await folderRows(), await photoFolders()];

    expect(await undo(removed.body.change_id, 4)).toEqual({
      status: 409,
      body: { error: "changed_later", photo_ids: [], folder_ids: ["folder-jeju-day1"] },
    });
    expect([await folderRows(), await photoFolders()]).toEqual(before);
  });

  it("그사이 위 폴더도 지웠을 때, 지운 폴더 안으로 되살리지 않고 그 위 폴더를 알려야 한다", async () => {
    const removed = await remove("folder-jeju", 4, 2);
    // 여행에는 제주의 사진 4장과 올라온 1일차, 2일차가 있다.
    await remove("folder-travel", 4, 2);

    expect(await undo(removed.body.change_id, 4)).toMatchObject({
      status: 409,
      body: { error: "changed_later", folder_ids: expect.arrayContaining(["folder-travel"]) },
    });
    expect((await folderRow("folder-jeju")).deleted_at).not.toBeNull();
  });

  it("되살릴 자리에 같은 이름을 새로 만들었을 때, 되살린 폴더에 번호를 붙여야 한다", async () => {
    const removed = await remove("folder-jeju", 4, 2);
    const made = await create("2026.10 제주", "folder-travel");

    expect((await undo(removed.body.change_id, 4)).status).toBe(200);

    expect(await folderRow("folder-jeju")).toMatchObject({ parent_id: "folder-travel", name: "2026.10 제주 (2)", deleted_at: null });
    expect(await folderRow(made)).toMatchObject({ name: "2026.10 제주", deleted_at: null });
    expect(await folderRow("folder-jeju-day1")).toMatchObject({ parent_id: "folder-jeju", name: "1일차" });
  });

  it("번호를 붙여 올린 하위 폴더를 되돌릴 때, 원래 이름으로 돌아가야 한다", async () => {
    await create("1일차", "folder-travel");
    const removed = await remove("folder-jeju", 4, 2);

    expect((await undo(removed.body.change_id, 4)).status).toBe(200);

    expect(await folderRow("folder-jeju-day1")).toMatchObject({ parent_id: "folder-jeju", name: "1일차" });
    expect(await undo(removed.body.change_id, 4)).toMatchObject({ status: 409, body: { error: "already_undone" } });
  });

  it("되돌린 사진이 지운 폴더로 들게 되는 다른 변경은, 폴더를 되살리지 않으니 여전히 막혀야 한다", async () => {
    const photo = (await photosIn("folder-keep"))[0]!;
    const moved = await request("PATCH", "/photos", { photos: [{ id: photo, set: { folder_id: "folder-blog" } }] });
    await remove("folder-keep", 5, 0);

    expect(await undo(moved.body.change_id)).toMatchObject({ status: 409, body: { error: "changed_later", photo_ids: [photo] } });
  });
});

/** `marker`가 든 읽기를 처음 마친 직후에 `then`을 한 번 실행하는 DB. 계획을 읽은 뒤 쓰기 전에 다른 기기가 끼어든 것과 같다. */
function interrupting(db: D1Database, marker: string, then: () => Promise<unknown>) {
  let done = false;
  return new Proxy(db, {
    get(target, key) {
      if (key !== "prepare") return Reflect.get(target, key);
      return (query: string) => {
        const statement = target.prepare(query);
        if (!query.includes(marker)) return statement;
        const bound = (inner: D1PreparedStatement): D1PreparedStatement =>
          new Proxy(inner, {
            get(stmt, name) {
              if (name === "bind") return (...values: unknown[]) => bound(stmt.bind(...values));
              if (name === "all") {
                return async () => {
                  const result = await stmt.all();
                  if (!done) {
                    done = true;
                    await then();
                  }
                  return result;
                };
              }
              return Reflect.get(stmt, name);
            },
          });
        return bound(statement);
      };
    },
  });
}

describe("이름을 정한 뒤 쓰기 전에 같은 이름이 생길 때", () => {
  it("폴더만 지우기는, 다시 계획해 다음 번호를 붙여야 한다", async () => {
    const { DB } = await server.env();
    const db = interrupting(DB, "SELECT name, sort_order FROM folders", () => create("1일차", "folder-travel"));

    const response = await folderRoutes.request(
      "/folder-jeju/remove",
      {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ change_id: crypto.randomUUID(), confirmed_photo_count: 4, confirmed_folder_count: 2 }),
      },
      { DB: db },
    );

    expect(response.status).toBe(200);
    expect(await folderRow("folder-jeju-day1")).toMatchObject({ parent_id: "folder-travel", name: "1일차 (2)" });
  });

  it("되돌리기는, 이름을 다시 정해 다음 번호를 붙여야 한다", async () => {
    const removed = await remove("folder-jeju", 4, 2);
    await create("2026.10 제주", "folder-travel");
    const { DB } = await server.env();
    const db = interrupting(DB, "WITH moving AS", () => create("2026.10 제주 (2)", "folder-travel"));

    await undoChange(db, removed.body.change_id, 4);

    expect(await folderRow("folder-jeju")).toMatchObject({ name: "2026.10 제주 (3)", deleted_at: null });
  });
});

/** D1이 읽고 쓴 행. 라우트를 그 DB로 직접 불러 배치마다 `meta`를 더한다. */
function counting(db: D1Database) {
  const total = { rows_read: 0, rows_written: 0 };
  const add = (results: D1Result[]) => {
    for (const { meta } of results) {
      total.rows_read += meta.rows_read;
      total.rows_written += meta.rows_written;
    }
    return results;
  };
  const wrapped = new Proxy(db, {
    get(target, key) {
      if (key === "batch") return async (statements: D1PreparedStatement[]) => add(await target.batch(statements));
      if (key === "prepare") {
        return (query: string) => {
          const statement = target.prepare(query);
          return new Proxy(statement, {
            get(inner, name) {
              if (name === "bind") return (...values: unknown[]) => statement.bind(...values);
              if (name === "all" || name === "first" || name === "run") {
                return async (...args: unknown[]) => {
                  const result = await (inner as any)[name](...args);
                  if (name !== "first") add([result]);
                  return result;
                };
              }
              return Reflect.get(inner, name);
            },
          });
        };
      }
      return Reflect.get(target, key);
    },
  });
  return { db: wrapped, total };
}

describe("1,000장을 넘는 폴더", () => {
  it("1,200장일 때, 지우고 되돌릴 수 있고 되돌린 답에는 사진을 넣지 않아야 한다", async () => {
    const id = await create("큰 폴더", "folder-travel");
    await addPhotos(1_200, "big", id);

    const removed = await remove(id, 1_200, 0);

    expect(removed.body.photo_count).toBe(1_200);
    expect(await photosIn(id)).toEqual([]);
    const undone = await undo(removed.body.change_id, 1_200);
    expect(undone.status).toBe(200);
    expect(undone.body).toMatchObject({ changed_count: 1_200, photos: [] });
    expect(await photosIn(id)).toHaveLength(1_200);
  });

  it("사진 1,000장을 지우고 되돌릴 때 D1이 읽고 쓴 행을 잰다", async () => {
    const id = await create("천 장", "folder-travel");
    await addPhotos(1_000, "thousand", id);
    const { DB } = await server.env();

    const removing = counting(DB);
    const response = await folderRoutes.request(
      `/${id}/remove`,
      {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ change_id: crypto.randomUUID(), confirmed_photo_count: 1_000, confirmed_folder_count: 0 }),
      },
      { DB: removing.db },
    );
    const { change_id } = (await response.json()) as { change_id: string };
    const undoing = counting(DB);
    await undoChange(undoing.db, change_id, 1_000);

    console.log(`폴더만 지우기 1,000장: ${JSON.stringify(removing.total)}, 되돌리기: ${JSON.stringify(undoing.total)}`);
    expect(response.status).toBe(200);
    expect(await photosIn(id)).toHaveLength(1_000);
  });
});

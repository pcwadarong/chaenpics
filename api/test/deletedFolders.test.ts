import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { describe, expect, it } from "vitest";
import { changePhotos } from "../src/changes.ts";
import { countBlogWaiting } from "../src/jobs/notify.ts";
import { library } from "../seed/library.ts";
import { useServer, type Json } from "./server.ts";

const MIGRATIONS = join(import.meta.dirname, "../migrations");
const FOLDER_DELETE = "0017_folder_delete.sql";

/** `upTo` 앞의 마이그레이션만 넣은 DB. 배포한 D1에 0017을 얹는 순간을 흉내 낸다. */
function dbBefore(upTo: string) {
  const db = new DatabaseSync(":memory:");
  db.exec("PRAGMA foreign_keys = ON");
  for (const file of readdirSync(MIGRATIONS).filter((name) => name.endsWith(".sql") && name < upTo).sort()) {
    db.exec(readFileSync(join(MIGRATIONS, file), "utf8"));
  }
  return db;
}

describe("0017 마이그레이션", () => {
  const folderRows = (db: DatabaseSync) => db.prepare("SELECT rowid, * FROM folders ORDER BY rowid").all();
  const addFolder = (db: DatabaseSync, id: string, parent: string | null, name: string) =>
    db
      .prepare("INSERT INTO folders (id, parent_id, name, sort_order, offline_pinned, updated_at) VALUES (?, ?, ?, 0, 0, '2026-12-01T00:00:00Z')")
      .run(id, parent, name);

  it("이미 있는 폴더에 얹었을 때, 값과 순서는 그대로이고 새 칸은 모두 비어 있어야 한다", () => {
    const db = dbBefore(FOLDER_DELETE);
    addFolder(db, "f-trip", null, "여행");
    addFolder(db, "f-jeju", "f-trip", "2026.10 제주");
    db.prepare("UPDATE folders SET offline_pinned = 1, sort_order = 3 WHERE id = 'f-jeju'").run();
    const before = folderRows(db);

    db.exec(readFileSync(join(MIGRATIONS, FOLDER_DELETE), "utf8"));

    expect(folderRows(db)).toEqual(before.map((row) => ({ ...row, deleted_at: null, trash_change_id: null })));
  });

  it.each([
    ["맨 위", null],
    ["하위 폴더", "f-trip"],
  ])("%s에 같은 이름을 만들 때, 얹은 뒤에도 막혀야 한다", (_, parent) => {
    const db = dbBefore(FOLDER_DELETE);
    addFolder(db, "f-trip", null, "여행");
    addFolder(db, "f-jeju", parent, "제주");
    db.exec(readFileSync(join(MIGRATIONS, FOLDER_DELETE), "utf8"));

    expect(() => addFolder(db, "f-jeju-2", parent, "제주")).toThrow(/UNIQUE constraint failed/);
  });

  it("지운 폴더와 같은 이름일 때, 새로 만들 수 있고 지운 것을 살리면 막혀야 한다", () => {
    const db = dbBefore("9999");
    addFolder(db, "f-jeju", null, "제주");
    db.prepare("UPDATE folders SET deleted_at = '2026-12-29T00:00:00Z' WHERE id = 'f-jeju'").run();

    addFolder(db, "f-jeju-2", null, "제주");

    expect(() => db.prepare("UPDATE folders SET deleted_at = NULL WHERE id = 'f-jeju'").run()).toThrow(/UNIQUE constraint failed/);
  });
});

const server = useServer();

/** 지우는 라우트는 다음 PR이라, 지운 상태를 DB에 바로 만든다. */
async function markDeleted(...ids: string[]) {
  const { DB } = await server.env();
  await DB.prepare("UPDATE folders SET deleted_at = '2026-12-29T00:00:00Z' WHERE id IN (SELECT value FROM json_each(?))")
    .bind(JSON.stringify(ids))
    .run();
}

const photo = async (id: string): Promise<Json> => (await server.request("GET", `/photos/${id}`)).body;
const folderIds = async () => ((await server.request("GET", "/folders")).body.items as Json[]).map(({ id }) => id);
const day1Photo = library.photos!.find(({ folder_id }) => folder_id === "folder-jeju-day1")!.id as string;

describe("지운 폴더를 읽을 때", () => {
  it("목록과 그 폴더의 사진을 받을 때, 지운 폴더는 없는 것이어야 한다", async () => {
    await markDeleted("folder-jeju-day2");

    expect(await folderIds()).toEqual(library.folders!.map(({ id }) => id).filter((id) => id !== "folder-jeju-day2"));
    expect(await server.request("GET", "/folders/folder-jeju-day2/photos")).toEqual({
      status: 404,
      body: { error: "folder_not_found", folder_ids: ["folder-jeju-day2"] },
    });
  });

  it("살아 있는 폴더를 줄 때, 지운 시각과 휴지통 묶음 칸은 넣지 않아야 한다", async () => {
    const { body } = await server.request("GET", "/folders");

    expect(Object.keys(body.items[0]).sort()).toEqual(Object.keys(library.folders![0]!).sort());
  });

  it("/sync로 폴더를 받을 때, 지운 폴더는 빠져야 한다", async () => {
    const { token } = (await server.request("GET", "/sync")).body;
    await markDeleted("folder-jeju-day2");
    await server.request("POST", "/folders", { name: "오사카", parent_id: null });

    const { body } = await server.request("GET", `/sync?${new URLSearchParams({ since: token })}`);

    expect(body.folders.map(({ id }: Json) => id)).not.toContain("folder-jeju-day2");
    expect(body.folders).toHaveLength(library.folders!.length);
  });

  it("블로그 대기를 셀 때, 지운 폴더의 사진은 세지 않아야 한다", async () => {
    const { DB } = await server.env();
    const later = Date.parse("2100-01-01T00:00:00Z");
    expect(await countBlogWaiting(DB, later)).toBeGreaterThan(0);

    await markDeleted("folder-blog");

    expect(await countBlogWaiting(DB, later)).toBe(0);
  });
});

describe("지운 폴더에 쓸 때", () => {
  it("하위 폴더를 만들 때, 위 폴더가 지워졌으면 404이고 아무것도 생기지 않아야 한다", async () => {
    await markDeleted("folder-jeju");

    expect(await server.request("POST", "/folders", { name: "3일차", parent_id: "folder-jeju" })).toEqual({
      status: 404,
      body: { error: "folder_not_found", folder_ids: ["folder-jeju"] },
    });
    const { DB } = await server.env();
    expect(await DB.prepare("SELECT count(*) AS n FROM folders").first("n")).toBe(library.folders!.length);
  });

  it("지운 폴더와 같은 자리에 같은 이름을 만들 때, 만들어져야 한다", async () => {
    await markDeleted("folder-jeju-day1");

    const created = await server.request("POST", "/folders", { name: "1일차", parent_id: "folder-jeju" });

    expect(created.status).toBe(201);
    expect(created.body).not.toHaveProperty("deleted_at");
  });

  it("살아 있는 폴더와 같은 이름일 때, 여전히 409여야 한다", async () => {
    await markDeleted("folder-jeju-day1");

    expect(await server.request("POST", "/folders", { name: "2일차", parent_id: "folder-jeju" })).toEqual({
      status: 409,
      body: { error: "folder_name_taken" },
    });
  });

  it("사진을 지운 폴더로 기록할 때, 404여야 한다", async () => {
    await markDeleted("folder-keep");

    const { status, body } = await server.request("POST", "/photos", {
      folder_id: "folder-keep",
      sha256: "0".repeat(64),
      md5: "0".repeat(32),
      mime: "image/heic",
      bytes: 1,
      width: 1,
      height: 1,
      duration_ms: null,
      kind: "photo",
      favorite: false,
      film_stock: null,
      roll_no: null,
      taken_at_original: "2026-12-19T15:30:00Z",
      taken_at_override: null,
      tz_offset: 540,
      lat: null,
      lng: null,
      location_override: null,
      place_name: null,
      source: "photo_library",
      source_asset_id: "asset-new",
      file_name: "IMG_0001.HEIC",
      exif_json: null,
    });

    expect({ status, body }).toEqual({ status: 404, body: { error: "folder_not_found", folder_ids: ["folder-keep"] } });
  });

  it("지운 폴더로 옮길 때, 404이고 사진은 그대로여야 한다", async () => {
    await markDeleted("folder-keep");

    expect(await server.request("PATCH", "/photos", { photos: [{ id: day1Photo, set: { folder_id: "folder-keep" } }] })).toEqual({
      status: 404,
      body: { error: "folder_not_found", folder_ids: ["folder-keep"] },
    });
    expect((await photo(day1Photo)).folder_id).toBe("folder-jeju-day1");
  });

  it("확인한 뒤 쓰기 전에 폴더가 지워졌을 때, 쓰지 않고 요청도 남기지 않아야 한다", async () => {
    const { DB } = await server.env();
    await markDeleted("folder-keep");
    const request = { id: "change-late", fingerprint: "x" };

    await expect(changePhotos(DB, "edit", [{ id: day1Photo, after: { folder_id: "folder-keep" } }], undefined, request)).rejects.toMatchObject({
      status: 404,
      code: "folder_not_found",
    });
    expect((await photo(day1Photo)).folder_id).toBe("folder-jeju-day1");
    expect(await DB.prepare("SELECT count(*) AS n FROM photo_changes WHERE change_id LIKE '%change-late'").first("n")).toBe(0);
  });
});

describe("지운 폴더의 사진을 복구할 때", () => {
  const trash = (id: string) => server.request("POST", "/photos/trash", { photo_ids: [id] });
  const restore = (id: string) => server.request("POST", "/photos/restore", { photo_ids: [id] });

  it.each([
    ["바로 위 폴더가 살아 있으면", ["folder-jeju-day1"], "folder-jeju"],
    ["두 칸 위가 살아 있으면", ["folder-jeju-day1", "folder-jeju"], "folder-travel"],
    ["위가 모두 지워졌으면", ["folder-jeju-day1", "folder-jeju", "folder-travel"], "folder-inbox"],
  ])("%s, 살아 있는 가장 가까운 폴더로 꺼내야 한다", async (_, deleted, into) => {
    await trash(day1Photo);
    await markDeleted(...deleted);

    const restored = await restore(day1Photo);

    expect(restored.status).toBe(200);
    expect(restored.body.photos[0]).toMatchObject({ id: day1Photo, folder_id: into, deleted_at: null });
  });

  it("폴더가 살아 있으면, 지금처럼 폴더는 기록하지 않아야 한다", async () => {
    await trash(day1Photo);

    const { body } = await restore(day1Photo);

    const { DB } = await server.env();
    const after = await DB.prepare("SELECT after_json FROM photo_changes WHERE change_id = ?").bind(body.change_id).first("after_json");
    expect(JSON.parse(after as string)).toEqual({ deleted_at: null });
    expect(body.photos[0].folder_id).toBe("folder-jeju-day1");
  });

  it("꺼낸 복구를 되돌릴 때, 원래 폴더의 휴지통으로 돌아가야 한다", async () => {
    await trash(day1Photo);
    await markDeleted("folder-jeju-day1");
    const { body } = await restore(day1Photo);

    const undone = await server.request("POST", `/changes/${body.change_id}/undo`, {});

    expect(undone.status).toBe(200);
    expect(await photo(day1Photo)).toMatchObject({ folder_id: "folder-jeju-day1", deleted_at: expect.any(String) });
  });

  it("확인한 뒤 쓰기 전에 폴더가 지워졌을 때, 쓰지 않고 다시 보내라고 409를 주어야 한다", async () => {
    const { DB } = await server.env();
    await trash(day1Photo);
    await markDeleted("folder-jeju-day1");

    await expect(changePhotos(DB, "restore", [{ id: day1Photo, after: { deleted_at: null } }], undefined)).rejects.toMatchObject({
      status: 409,
      code: "folder_changed",
    });
    expect((await photo(day1Photo)).deleted_at).not.toBeNull();
  });
});

describe("되돌리면 지운 폴더에 들게 될 때", () => {
  it("옮기기를 되돌릴 때, 그 뒤에 바뀐 사진으로 막고 사진은 옮긴 곳에 두어야 한다", async () => {
    const moved = await server.request("PATCH", "/photos", { photos: [{ id: day1Photo, set: { folder_id: "folder-keep" } }] });
    await markDeleted("folder-jeju-day1");

    expect(await server.request("POST", `/changes/${moved.body.change_id}/undo`, {})).toEqual({
      status: 409,
      body: { error: "changed_later", photo_ids: [day1Photo] },
    });
    expect((await photo(day1Photo)).folder_id).toBe("folder-keep");
  });

  it("휴지통 보내기를 되돌릴 때, 막고 사진은 휴지통에 두어야 한다", async () => {
    const trashed = await server.request("POST", "/photos/trash", { photo_ids: [day1Photo] });
    await markDeleted("folder-jeju-day1");

    expect((await server.request("POST", `/changes/${trashed.body.change_id}/undo`, {})).body.error).toBe("changed_later");
    expect((await photo(day1Photo)).deleted_at).not.toBeNull();
  });
});

describe("지운 폴더의 이름을 바꿀 때", () => {
  const rename = (id: string, name: string) => server.request("PATCH", `/folders/${id}`, { name });
  const renames = async () => {
    const { DB } = await server.env();
    return DB.prepare("SELECT count(*) AS n FROM photo_changes WHERE action = 'folder_rename'").first("n");
  };

  it.each([
    ["다른 이름이면", "첫날"],
    ["지금 이름과 같아도", "1일차"],
  ])("%s, 404이고 이름과 기록은 그대로여야 한다", async (_, name) => {
    await markDeleted("folder-jeju-day1");

    expect(await rename("folder-jeju-day1", name)).toEqual({
      status: 404,
      body: { error: "folder_not_found", folder_ids: ["folder-jeju-day1"] },
    });
    const { DB } = await server.env();
    expect(await DB.prepare("SELECT name FROM folders WHERE id = 'folder-jeju-day1'").first("name")).toBe("1일차");
    expect(await renames()).toBe(0);
  });

  it("지운 형제와 같은 이름일 때, 바꿀 수 있어야 한다", async () => {
    await markDeleted("folder-jeju-day1");

    const renamed = await rename("folder-jeju-day2", "1일차");

    expect(renamed.status).toBe(200);
    expect(renamed.body).toMatchObject({ id: "folder-jeju-day2", name: "1일차" });
    expect(renamed.body).not.toHaveProperty("deleted_at");
  });

  it("살아 있는 형제와 같은 이름일 때, 여전히 409여야 한다", async () => {
    await markDeleted("folder-jeju-day1");

    expect(await server.request("POST", "/folders", { name: "3일차", parent_id: "folder-jeju" })).toMatchObject({ status: 201 });
    expect(await rename("folder-jeju-day2", "3일차")).toEqual({ status: 409, body: { error: "folder_name_taken" } });
  });
});

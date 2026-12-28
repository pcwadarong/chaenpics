import { Hono } from "hono";
import { z } from "zod";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { mapPage, readPage } from "../page.ts";
import { assertFoldersExist, LIVE_FOLDER, readPhotoPage, toPhoto } from "../photo.ts";
import { normalizeName, nowUtc, parseBody } from "../validate.ts";

export type FolderRow = { offline_pinned: 0 | 1; [column: string]: string | number | null };

/** 지운 시각과 휴지통 묶음은 주지 않는다. 목록에는 살아 있는 폴더만 나가서 늘 비어 있다. */
export const toFolder = ({ deleted_at: _, trash_change_id: __, ...row }: FolderRow) => ({
  ...row,
  offline_pinned: row.offline_pinned === 1,
});

/** 새로 가져온 사진이 들어오는 폴더. 첫 마이그레이션이 만든다. 이름은 바뀔 수 있어서 id로 정해 둔다. */
export const INBOX_FOLDER_ID = "folder-inbox";

const newFolder = z.strictObject({ name: z.string(), parent_id: z.string().min(1).nullable() });
const renameBody = z.strictObject({ name: z.string() });

/**
 * 폴더 이름 바꾸기의 기록. 사진이 없어 `photo_id`는 빈 글자라, 바뀐 사진을 찾는 SQL(`photo_id <> ''`)에 걸리지 않는다.
 * `change_id` 앞의 `folder:`는 앱이 정해 보내는 변경 id와 겹치지 않게 붙인다. 폴더 만들기처럼 되돌리기는 없고,
 * 이 id로 `POST /changes/:id/undo`를 보내도 409로 끝난다(folders.test.ts).
 * 이 줄이 목록의 `revision`(page.ts)을 바꾸고 `/sync`가 폴더를 통째로 다시 주게 한다(sync.ts의 `folderRenamed`).
 */
export const FOLDER_RENAME = "folder_rename";

export const folders = new Hono<AppEnv>()
  .get("/", async (c) => {
    const page = await readPage<FolderRow>(c.env.DB, c.req.query("cursor"), { from: "folders", where: LIVE_FOLDER });
    return c.json(mapPage(page, toFolder));
  })
  .get("/inbox", async (c) => {
    await assertFoldersExist(c.env.DB, [INBOX_FOLDER_ID]);
    return c.json({ id: INBOX_FOLDER_ID });
  })
  /**
   * 같은 위치의 맨 뒤에 만든다. 이름이 겹치는지는 DB의 유니크 인덱스가 정해서, 동시에 만들어도 하나만 생긴다.
   * 위 폴더가 살아 있는지는 쓰는 문장에서 한 번 더 본다. 확인한 뒤에 위 폴더가 지워지면 아무 데도 보이지 않는 폴더가 생긴다.
   */
  .post("/", async (c) => {
    const { name: rawName, parent_id } = await parseBody(c.req.raw, newFolder);
    if (parent_id !== null) await assertFoldersExist(c.env.DB, [parent_id]);
    const name = normalizeName(rawName, "folder");

    const created = await c.env.DB.prepare(
      `INSERT INTO folders (id, parent_id, name, sort_order, offline_pinned, updated_at)
       SELECT * FROM (SELECT ?1, ?2, ?3, ifnull(max(sort_order), -1) + 1, 0, ?4 FROM folders WHERE parent_id IS ?2)
       WHERE ?2 IS NULL OR EXISTS (SELECT 1 FROM folders WHERE id = ?2 AND ${LIVE_FOLDER})
       ON CONFLICT DO NOTHING RETURNING *`,
    )
      .bind(crypto.randomUUID(), parent_id, name, nowUtc())
      .first<FolderRow>();
    if (created === null && parent_id !== null) await assertFoldersExist(c.env.DB, [parent_id]);
    if (created === null) throw new ApiError(409, "folder_name_taken");
    return c.json(toFolder(created), 201);
  })
  /**
   * 이름만 바꾼다. 같은 위치의 다른 폴더가 쓰는 이름이면 409 `folder_name_taken`, 받은 편지함은 409 `inbox_rename_forbidden`이다.
   * 이름은 만들 때와 같은 규칙으로 맞춘다(`normalizeName`). 지금 이름과 같으면 기록도 시각도 바꾸지 않고 그대로 준다.
   * 그래서 답을 못 받아 다시 보내도 같은 답이 온다. 기록, 이름, 시각은 한 트랜잭션에 쓰고 겹치는지도 그 안에서 본다.
   * 지운 폴더는 없는 것으로 봐서 404이고, 겹침도 살아 있는 폴더끼리만 본다. 쓰는 문장마다 살아 있는지를 다시 걸어
   * 확인한 뒤에 지워져도 지운 폴더의 이름이 바뀌지 않는다.
   */
  .patch("/:id", async (c) => {
    const db = c.env.DB;
    const id = c.req.param("id");
    const name = normalizeName((await parseBody(c.req.raw, renameBody)).name, "folder");
    if (id === INBOX_FOLDER_ID) throw new ApiError(409, "inbox_rename_forbidden");
    const changeId = `folder:${crypto.randomUUID()}`;
    const now = nowUtc();
    const named = (value: string) => `json_object('folders', json_object(f.id, json_object('name', ${value})))`;
    const [, , current] = await db.batch<FolderRow>([
      db
        .prepare(
          `INSERT INTO photo_changes (change_id, photo_id, action, before_json, after_json, changed_at)
           SELECT ?1, '', '${FOLDER_RENAME}', ${named("f.name")}, ${named("?3")}, ?4 FROM folders f
           WHERE f.id = ?2 AND f.${LIVE_FOLDER} AND f.name <> ?3
             AND NOT EXISTS (SELECT 1 FROM folders o
               WHERE o.parent_id IS f.parent_id AND o.name = ?3 AND o.id <> f.id AND o.${LIVE_FOLDER})`,
        )
        .bind(changeId, id, name, now),
      db
        .prepare(
          `UPDATE folders SET name = ?3, updated_at = max(updated_at, ?4)
           WHERE id = ?2 AND ${LIVE_FOLDER} AND EXISTS (SELECT 1 FROM photo_changes WHERE change_id = ?1)`,
        )
        .bind(changeId, id, name, now),
      db.prepare("SELECT * FROM folders WHERE id = ?").bind(id),
    ]);
    const folder = current!.results[0];
    if (folder === undefined || folder.deleted_at !== null) throw new ApiError(404, "folder_not_found", { folder_ids: [id] });
    // 기록을 남기지 못한 까닭은 둘뿐이다. 이미 그 이름이었거나(그대로 준다), 같은 위치의 다른 폴더가 그 이름을 쓴다.
    if (folder.name !== name) throw new ApiError(409, "folder_name_taken");
    return c.json(toFolder(folder));
  })
  /** 이 폴더에 바로 든 사진만 준다. 하위 폴더와 휴지통은 뺀다. 빈 폴더는 빈 목록, 없는 폴더는 404다. */
  .get("/:id/photos", async (c) => {
    const folderId = c.req.param("id");
    await assertFoldersExist(c.env.DB, [folderId]);
    const page = await readPhotoPage(c.env.DB, c.req.query("cursor"), {
      name: `folder:${folderId}`,
      where: "folder_id = ?2 AND deleted_at IS NULL",
      params: [folderId],
    });
    return c.json(mapPage(page, toPhoto));
  });

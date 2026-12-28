import { Hono } from "hono";
import { z } from "zod";
import type { AppEnv } from "../env.ts";
import { changeRequest, movePhotosOut, type ChangeRequest } from "../changes.ts";
import { ApiError } from "../errors.ts";
import { FOLDER_REMOVE, folderWrites, freeName, isNameConflict, type FolderValue } from "../folderChanges.ts";
import { mapPage, readPage } from "../page.ts";
import { personOnce, retrying, UNUSED_ID } from "../people.ts";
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
const removeBody = z.strictObject({
  /** 다시 보내도 또 지우지 않고 처음 결과를 주려면 앱이 정한 id가 있어야 한다. */
  change_id: z.uuid().toLowerCase(),
  /** 사용자가 확인한 수. 휴지통 밖의 바로 든 사진과 살아 있는 바로 아래 폴더다. 빈 폴더는 둘 다 0이다. */
  confirmed_photo_count: z.int().nonnegative(),
  confirmed_folder_count: z.int().nonnegative(),
});

type RemovePlan = { before: Record<string, FolderValue>; after: Record<string, FolderValue>; target: string; photoCount: number };

/**
 * 폴더만 지우기의 계획. 바로 든 사진은 위 폴더(맨 위면 받은 편지함)로, 바로 아래 폴더는 위 폴더(맨 위면 맨 위)로 올린다.
 * 올라간 자리에 같은 이름이 있으면 번호를 붙이고(`freeName`) 그 자리의 맨 뒤에 둔다. 확인한 수와 지금 수가 다르면 409로 새 수를 준다.
 * 읽기만 한다. 쓰는 문장이 이 계획을 그때의 값과 다시 견준다.
 */
async function planRemoval(db: D1Database, id: string, confirmedPhotos: number, confirmedFolders: number): Promise<RemovePlan> {
  const [folder, children, photos] = await db.batch<FolderRow>([
    db.prepare(`SELECT * FROM folders WHERE id = ? AND ${LIVE_FOLDER}`).bind(id),
    db.prepare(`SELECT * FROM folders WHERE parent_id = ? AND ${LIVE_FOLDER} ORDER BY sort_order, rowid`).bind(id),
    db.prepare("SELECT count(*) AS n FROM photos WHERE folder_id = ? AND deleted_at IS NULL").bind(id),
  ]);
  const removed = folder!.results[0];
  if (removed === undefined) throw new ApiError(404, "folder_not_found", { folder_ids: [id] });
  const photoCount = photos!.results[0]!.n as number;
  const moving = children!.results;
  if (photoCount !== confirmedPhotos || moving.length !== confirmedFolders) {
    throw new ApiError(409, "confirmation_required", { photo_count: photoCount, folder_count: moving.length });
  }
  const parent = removed.parent_id as string | null;
  const { results: siblings } = await db
    .prepare(`SELECT name, sort_order FROM folders WHERE parent_id IS ? AND id <> ? AND ${LIVE_FOLDER}`)
    .bind(parent, id)
    .all<{ name: string; sort_order: number }>();
  const taken = new Set(siblings.map(({ name }) => name));
  const lastOrder = Math.max(-1, ...siblings.map(({ sort_order }) => sort_order));
  const value = (row: FolderRow): FolderValue => ({
    parent_id: row.parent_id as string | null,
    name: row.name as string,
    sort_order: row.sort_order as number,
    deleted_at: null,
  });
  const before = Object.fromEntries([removed, ...moving].map((row) => [row.id as string, value(row)]));
  const after: Record<string, FolderValue> = { [id]: { ...value(removed), deleted_at: nowUtc() } };
  moving.forEach((row, index) => {
    const name = freeName(row.name as string, taken);
    taken.add(name);
    after[row.id as string] = { parent_id: parent, name, sort_order: lastOrder + 1 + index, deleted_at: null };
  });
  return { before, after, target: parent ?? INBOX_FOLDER_ID, photoCount };
}

/**
 * 계획을 쓴다. 첫 문장이 기록을 남기는데, 폴더와 그 아래 폴더가 계획을 세울 때와 같고(이름, 자리, 순서) 사진 수가 그대로일 때만이다.
 * 나머지는 그 기록이 있을 때만 쓴다. 그래서 그사이에 사진이 들고 나거나 하위 폴더가 생기면 아무것도 바뀌지 않고, 다시 계획한다(`retrying`).
 * 올라간 자리에 같은 이름이 그사이 생기면 유니크 인덱스가 트랜잭션 전체를 막는다. 그때도 다시 계획한다.
 */
async function writeRemoval(db: D1Database, id: string, request: ChangeRequest, plan: RemovePlan) {
  const now = nowUtc();
  const before = JSON.stringify({ folders: plan.before });
  const after = JSON.stringify({ folders: { ...plan.after, [id]: { ...plan.after[id]!, deleted_at: now } } });
  try {
    await db.batch([
      db
        .prepare(
          `INSERT INTO person_changes (change_id, action, before_json, after_json, changed_at)
           SELECT ?1, '${FOLDER_REMOVE}', ?2, ?3, ?4
           WHERE NOT EXISTS (SELECT 1 FROM json_each(?2, '$.folders') t LEFT JOIN folders f ON f.id = t.key AND f.${LIVE_FOLDER}
               WHERE f.id IS NULL OR f.parent_id IS NOT t.value ->> 'parent_id' OR f.name IS NOT t.value ->> 'name'
                 OR f.sort_order IS NOT t.value ->> 'sort_order')
             AND (SELECT count(*) FROM folders WHERE parent_id = ?5 AND ${LIVE_FOLDER}) = (SELECT count(*) - 1 FROM json_each(?2, '$.folders'))
             AND (SELECT count(*) FROM photos WHERE folder_id = ?5 AND deleted_at IS NULL) = ?6
             AND ${UNUSED_ID}`,
        )
        .bind(request.id, before, after, now, id, plan.photoCount),
      db
        .prepare(
          `INSERT INTO photo_changes (change_id, photo_id, action, before_json, after_json, changed_at)
           SELECT 'request:' || ?1, '', 'request', '{}', json_object('fingerprint', ?2, 'folder_id', ?3), ?4
           WHERE EXISTS (SELECT 1 FROM person_changes WHERE change_id = ?1)`,
        )
        .bind(request.id, request.fingerprint, id, now),
      ...movePhotosOut(db, request.id, now, id, plan.target),
      ...folderWrites("after_json").map((sql) => db.prepare(sql).bind(request.id, null, "{}", now)),
    ]);
  } catch (error) {
    if (!isNameConflict(error)) throw error;
  }
}

/** 지운 결과. 처음 응답과 다시 보낸 요청의 응답이 같은 모양이다. */
async function removal(db: D1Database, changeId: string) {
  type Found = { after_json: string; undone_at: string | null; photo_count: number; photo_folder_id: string | null };
  const found = (await db
    .prepare(
      `SELECT c.after_json, c.undone_at, (SELECT count(*) FROM photo_changes WHERE change_id = ?1) AS photo_count,
         (SELECT after_json ->> 'folder_id' FROM photo_changes WHERE change_id = ?1 LIMIT 1) AS photo_folder_id
       FROM person_changes c WHERE c.change_id = ?1`,
    )
    .bind(changeId)
    .first<Found>())!;
  const folders = (JSON.parse(found.after_json) as { folders: Record<string, FolderValue> }).folders;
  const [removedId, removed] = Object.entries(folders).find(([, value]) => value.deleted_at !== null)!;
  return {
    change_id: changeId,
    folder_id: removedId,
    /** 옮긴 사진의 수. 되돌릴 때 이 수를 확인받는다(`POST /changes/:id/undo`의 `confirmed_count`). */
    photo_count: found.photo_count,
    folder_count: Object.keys(folders).length - 1,
    /** 하위 폴더가 올라간 자리. null이면 맨 위다. */
    parent_id: removed.parent_id,
    /** 사진이 들어간 폴더. 맨 위 폴더를 지웠으면 받은 편지함이다. */
    photo_folder_id: removed.parent_id ?? INBOX_FOLDER_ID,
    undone: found.undone_at !== null,
  };
}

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
  /**
   * 폴더만 지우기. 빈 폴더도 이 길이다(확인한 수가 0, 0). 바로 든 휴지통 밖의 사진과 살아 있는 바로 아래 폴더를 한 칸 위로 올리고
   * 그 폴더에 지운 시각을 적는다. 줄은 지우지 않는다(휴지통 사진이 가리키고, 되돌릴 때 쓴다).
   * 사진 id는 받지 않고 서버가 쓰는 순간에 센다. 1,000장을 넘어도 답에는 수만 준다. 앱은 `/sync`로 맞춘다.
   * 받은 편지함은 지울 수 없다(400 `folder_not_removable`). 확인한 수가 다르면 409 `confirmation_required`에 지금 수를 준다.
   * `POST /changes/:id/undo`로 되돌린다.
   */
  .post("/:id/remove", async (c) => {
    const db = c.env.DB;
    const id = c.req.param("id");
    const body = await parseBody(c.req.raw, removeBody);
    if (id === INBOX_FOLDER_ID) throw new ApiError(400, "folder_not_removable");
    const request = await changeRequest(c.req, body.change_id, { ...body, change_id: undefined });
    return c.json(
      await personOnce(
        db,
        request,
        () =>
          retrying(db, request.id, async () => {
            const plan = await planRemoval(db, id, body.confirmed_photo_count, body.confirmed_folder_count);
            await writeRemoval(db, id, request, plan);
          }),
        removal,
      ),
    );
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

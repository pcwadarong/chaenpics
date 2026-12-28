import { Hono } from "hono";
import { z } from "zod";
import type { AppEnv } from "../env.ts";
import { changeRequest, movePhotosOut, restorePhotosIn, trashPhotosIn, type ChangeRequest } from "../changes.ts";
import { ApiError } from "../errors.ts";
import {
  FOLDER_BLOG,
  FOLDER_REMOVE,
  FOLDER_RESTORE,
  FOLDER_TRASH,
  FOLDER_TRASH_CLEAR,
  folderWrites,
  freeName,
  isNameConflict,
  type FolderValue,
} from "../folderChanges.ts";
import { mapPage, readPage } from "../page.ts";
import { personOnce, retrying, UNUSED_ID } from "../people.ts";
import { assertFoldersExist, IN_TRASHED_FOLDER, LIVE_FOLDER, LIVE_FOLDER_IDS, readPhotoPage, toPhoto } from "../photo.ts";
import { normalizeName, nowUtc, parseBody, webUrl } from "../validate.ts";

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
 * 폴더를 지우고 복구하는 요청. 사진 id는 받지 않고 서버가 쓰는 순간에 센다. 수는 라우트마다 뜻이 다르다.
 * - 폴더만 지우기: 휴지통 밖의 바로 든 사진과 살아 있는 바로 아래 폴더. 빈 폴더는 둘 다 0이다
 * - 안의 것까지 휴지통으로: 하위 폴더까지 휴지통 밖의 사진 전부와, 자기를 넣은 살아 있는 폴더 전부
 * - 폴더 칸 복구: 그 칸에 든 휴지통 사진과 묶음의 폴더 전부
 */
const countedBody = z.strictObject({
  /** 다시 보내도 또 바꾸지 않고 처음 결과를 주려면 앱이 정한 id가 있어야 한다. */
  change_id: z.uuid().toLowerCase(),
  confirmed_photo_count: z.int().nonnegative(),
  confirmed_folder_count: z.int().nonnegative(),
});
type Counted = z.infer<typeof countedBody>;

/** 블로그 글 주소의 길이. 보낸 글자와 저장할 모양(%로 바꾼 뒤)을 모두 센다. */
const MAX_BLOG_URL_LENGTH = 2_000;

/**
 * 블로그 글 주소. 사진의 링크와 같은 웹 주소 규칙(`webUrl`)에 더해 공백과 제어 문자가 든 주소를 받지 않는다.
 * `URL`은 앞뒤 공백을 지우고 가운데 줄바꿈과 탭을 조용히 빼서, 붙여 넣다 섞인 글자가 다른 주소로 저장된다.
 * 서버는 이 주소로 접속하거나 내용을 읽지 않는다. 앱이 누르면 브라우저로 연다.
 */
const blogUrl = z.string().transform((value) => {
  const url = /[\s\x00-\x1f\x7f]/.test(value) ? null : webUrl(value, MAX_BLOG_URL_LENGTH);
  if (url === null || url.length > MAX_BLOG_URL_LENGTH) throw new ApiError(400, "blog_url_invalid", { max_length: MAX_BLOG_URL_LENGTH });
  return url;
});
/** `url`이 null이면 뺀다. 다시 보내도 또 바꾸지 않고 처음 결과를 주려면 앱이 정한 id가 있어야 한다. */
const blogBody = z.strictObject({ change_id: z.uuid().toLowerCase(), url: blogUrl.nullable() });

/**
 * 여행 폴더는 맨 위의 살아 있는 `여행` 폴더 바로 아래 폴더다(docs/PLAN.md "폴더 추천"). 앱처럼 이름으로 찾아서, `여행`의 이름을 바꾸면
 * 여행 폴더가 없어진다. `f`가 볼 폴더, `?5`가 `TRIP_FOLDER_NAME`이다.
 */
const TRIP_FOLDER_NAME = "여행";
const IS_TRIP = `ifnull(f.parent_id IN (SELECT id FROM folders WHERE parent_id IS NULL AND name = ?5 AND ${LIVE_FOLDER}), 0)`;

/** 한 자리의 맨 뒤 순서. 새 폴더(`POST /`)와 같이 지운 폴더의 줄도 센다. 지운 폴더가 되살아나도 순서가 겹치지 않는다. */
const LAST_ORDER = "(SELECT ifnull(max(sort_order), -1) FROM folders WHERE parent_id IS ?)";

const folderValue = (row: FolderRow): FolderValue => ({
  parent_id: row.parent_id as string | null,
  name: row.name as string,
  sort_order: row.sort_order as number,
  deleted_at: row.deleted_at as string | null,
  trash_change_id: row.trash_change_id as string | null,
});

type RemovePlan = {
  before: Record<string, FolderValue>;
  after: Record<string, FolderValue>;
  target: string;
  photoCount: number;
  /** 하위 폴더가 올라갈 자리와 계획할 때 그 자리의 맨 뒤 순서. 쓰는 순간 다르면 다시 계획한다. */
  parent: string | null;
  lastOrder: number;
};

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
  const [siblings, last] = await db.batch<{ name: string; n: number }>([
    db.prepare(`SELECT name FROM folders WHERE parent_id IS ? AND id <> ? AND ${LIVE_FOLDER}`).bind(parent, id),
    db.prepare(`SELECT ${LAST_ORDER} AS n`).bind(parent),
  ]);
  const taken = new Set(siblings!.results.map(({ name }) => name));
  const lastOrder = last!.results[0]!.n;
  const before = Object.fromEntries([removed, ...moving].map((row) => [row.id as string, folderValue(row)]));
  const after: Record<string, FolderValue> = { [id]: { ...folderValue(removed), deleted_at: nowUtc() } };
  moving.forEach((row, index) => {
    const name = freeName(row.name as string, taken);
    taken.add(name);
    after[row.id as string] = { ...folderValue(row), parent_id: parent, name, sort_order: lastOrder + 1 + index };
  });
  return { before, after, target: parent ?? INBOX_FOLDER_ID, photoCount, parent, lastOrder };
}

/**
 * 계획을 쓴다. 첫 문장이 기록을 남기는데, 폴더와 그 아래 폴더가 계획을 세울 때와 같고(이름, 자리, 순서) 사진 수가 그대로이며,
 * 사진이 갈 폴더가 살아 있고 올라갈 자리의 맨 뒤 순서가 그대로일 때만이다.
 * 나머지는 그 기록이 있을 때만 쓴다. 그래서 그사이에 사진이 들고 나거나 하위 폴더가 생기거나 올라갈 자리에 폴더가 생기면
 * 아무것도 바뀌지 않고, 다시 계획한다(`retrying`). 올라간 폴더가 새 폴더 앞에 놓이거나 순서가 겹치지 않는다.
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
             AND ?7 IN (${LIVE_FOLDER_IDS})
             AND (SELECT ifnull(max(sort_order), -1) FROM folders WHERE parent_id IS ?8) = ?9
             AND ${UNUSED_ID}`,
        )
        .bind(request.id, before, after, now, id, plan.photoCount, plan.target, plan.parent, plan.lastOrder),
      recordRequest(db, request, id, now),
      ...movePhotosOut(db, request.id, now, id, plan.target),
      ...folderWrites("after_json").map((sql) => db.prepare(sql).bind(request.id, null, "{}", now)),
    ]);
  } catch (error) {
    if (!isNameConflict(error)) throw error;
  }
}

/** 다시 보낸 요청을 알아보는 줄(`personOnce`). 폴더 기록을 남겼을 때만 남는다. */
const recordRequest = (db: D1Database, request: ChangeRequest, folderId: string, now: string) =>
  db
    .prepare(
      `INSERT INTO photo_changes (change_id, photo_id, action, before_json, after_json, changed_at)
       SELECT 'request:' || ?1, '', 'request', '{}', json_object('fingerprint', ?2, 'folder_id', ?3), ?4
       WHERE EXISTS (SELECT 1 FROM person_changes WHERE change_id = ?1)`,
    )
    .bind(request.id, request.fingerprint, folderId, now);

/**
 * 폴더 `?`와 그 아래의 살아 있는 폴더 전부. 지운 폴더 아래는 따라가지 않는다. 먼저 따로 버린 하위 폴더 묶음은 자기 칸으로 남는다.
 * 폴더는 수십 개라 위 폴더 id로 찾는 색인이 없어도 된다(docs/CACHING.md 1절, 58개).
 */
const SUBTREE = `WITH RECURSIVE subtree (id) AS (
    SELECT id FROM folders WHERE id = ? AND ${LIVE_FOLDER}
    UNION SELECT f.id FROM folders f JOIN subtree s ON f.parent_id = s.id WHERE f.${LIVE_FOLDER})`;

type TrashPlan = { before: Record<string, FolderValue>; photoCount: number };

/** 버리는 중인 사진이 섞이면 거절한다. 영상만 지우는 중인 사진(`purge_run_id`)은 휴지통에 넣을 수 없다(`changes.ts`의 `allChangeable`). */
const purging = (ids: { id: string }[]) => {
  if (ids.length > 0) throw new ApiError(409, "photo_purging", { photo_ids: ids.map(({ id }) => id).sort() });
};

/**
 * 안의 것까지 휴지통으로의 계획. 하위 폴더까지 살아 있는 폴더와 휴지통 밖의 사진을 센다. 확인한 수와 다르면 409로 새 수를 준다.
 * 폴더의 자리와 이름은 바꾸지 않아서 이름 겹침이 생기지 않는다(지운 폴더는 이름을 견주지 않는다).
 */
async function planTrash(db: D1Database, id: string, { confirmed_photo_count, confirmed_folder_count }: Counted): Promise<TrashPlan> {
  const [folders, photos, locked] = await db.batch<FolderRow>([
    db.prepare(`${SUBTREE} SELECT f.* FROM subtree JOIN folders f USING (id)`).bind(id),
    db.prepare(`${SUBTREE} SELECT count(*) AS n FROM photos WHERE folder_id IN subtree AND deleted_at IS NULL`).bind(id),
    db
      .prepare(`${SUBTREE} SELECT id FROM photos WHERE folder_id IN subtree AND deleted_at IS NULL AND purge_run_id IS NOT NULL`)
      .bind(id),
  ]);
  const rows = folders!.results;
  if (rows.length === 0) throw new ApiError(404, "folder_not_found", { folder_ids: [id] });
  purging(locked!.results as unknown as { id: string }[]);
  const photoCount = photos!.results[0]!.n as number;
  if (photoCount !== confirmed_photo_count || rows.length !== confirmed_folder_count) {
    throw new ApiError(409, "confirmation_required", { photo_count: photoCount, folder_count: rows.length });
  }
  return { before: Object.fromEntries(rows.map((row) => [row.id as string, folderValue(row)])), photoCount };
}

/**
 * 계획을 쓴다. 기록은 하위 폴더가 계획과 같고(더 생기거나 지워지지 않고, 자리, 이름, 순서가 그대로) 휴지통 밖의 사진 수가 그대로이며
 * 버리는 중인 사진이 없을 때만 남는다. 폴더는 계획 때의 값을 통째로 다시 쓰므로, 그사이 다른 기기가 바꾼 이름을 옛 이름으로 덮지 않으려면 견줘야 한다.
 * 폴더에 지운 시각과 묶음 표시를 먼저 쓰고, 그 표시로 사진을 찾아 휴지통에 넣는다(`trashPhotosIn`). 모두 그 기록이 있을 때만 쓴다.
 */
async function writeTrash(db: D1Database, id: string, request: ChangeRequest, plan: TrashPlan) {
  const now = nowUtc();
  const value = (folder: FolderValue) => ({ ...folder, deleted_at: now, trash_change_id: request.id });
  const before = JSON.stringify({ folders: plan.before });
  const after = JSON.stringify({
    folders: Object.fromEntries(Object.entries(plan.before).map(([key, folder]) => [key, value(folder)])),
    folder_id: id,
  });
  await db.batch([
    db
      .prepare(
        `${SUBTREE.replace("id = ?", "id = ?5")}
         INSERT INTO person_changes (change_id, action, before_json, after_json, changed_at)
         SELECT ?1, '${FOLDER_TRASH}', ?2, ?3, ?4
         WHERE (SELECT count(*) FROM subtree) = (SELECT count(*) FROM json_each(?2, '$.folders'))
           AND NOT EXISTS (SELECT 1 FROM json_each(?2, '$.folders') t LEFT JOIN folders f ON f.id = t.key
               WHERE t.key NOT IN subtree OR f.parent_id IS NOT t.value ->> 'parent_id' OR f.name IS NOT t.value ->> 'name'
                 OR f.sort_order IS NOT t.value ->> 'sort_order')
           AND (SELECT count(*) FROM photos WHERE folder_id IN subtree AND deleted_at IS NULL) = ?6
           AND NOT EXISTS (SELECT 1 FROM photos WHERE folder_id IN subtree AND deleted_at IS NULL AND purge_run_id IS NOT NULL)
           AND ${UNUSED_ID}`,
      )
      .bind(request.id, before, after, now, id, plan.photoCount),
    recordRequest(db, request, id, now),
    ...folderWrites("after_json").map((sql) => db.prepare(sql).bind(request.id, null, "{}", now)),
    ...trashPhotosIn(db, request.id, now),
  ]);
}

/** 휴지통에 머무는 날(`jobs/purgeTrash.ts`의 30일). 폴더 칸만 이 값으로 가린다. 사진은 정기 실행이 지운다. */
const TRASH_DAYS = 30;

/**
 * 휴지통의 폴더 칸. 묶음의 맨 위 폴더마다 한 줄이다. 그 칸에 든 사진이 남았거나 버린 지 30일이 안 됐으면 보인다.
 * 사진 없이 빈 하위 폴더만 버린 칸도 30일 동안 복구할 수 있다. 30일이 지나 정기 실행이 사진을 다 지우면 저절로 빠진다.
 * `/sync`의 `trashed_folders`도 이 목록이다.
 */
export const TRASHED_FOLDERS = `SELECT * FROM (
    SELECT f.id, f.name, f.parent_id, f.deleted_at, f.trash_change_id AS change_id,
      (SELECT count(*) FROM folders g WHERE g.trash_change_id = f.trash_change_id) AS folder_count,
      (SELECT count(*) FROM photos p WHERE ${IN_TRASHED_FOLDER("f.trash_change_id")}) AS photo_count
    FROM folders f
    WHERE f.trash_change_id IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM folders u WHERE u.id = f.parent_id AND u.trash_change_id = f.trash_change_id))
  WHERE photo_count > 0 OR unixepoch(deleted_at) > unixepoch('now') - ${TRASH_DAYS} * 86400
  ORDER BY deleted_at DESC, id`;

/** 폴더 칸의 맨 위 폴더인지. `?`가 폴더 id다. */
const TRASHED_TOP = `SELECT * FROM folders f WHERE f.id = ? AND f.trash_change_id IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM folders u WHERE u.id = f.parent_id AND u.trash_change_id = f.trash_change_id)`;

type RestorePlan = {
  trashChangeId: string;
  before: Record<string, FolderValue>;
  after: Record<string, FolderValue>;
  photoCount: number;
  /** 맨 위 폴더가 들어갈 자리. null이면 맨 위다. */
  parent: string | null;
  /** 맨 뒤에 둘 때 계획할 때 그 자리의 맨 뒤 순서. 원래 자리로 가면 원래 순서를 써서 null이다. */
  lastOrder: number | null;
};

/**
 * 폴더 칸 복구의 계획. 묶음의 폴더를 모두 살리고, 그 칸에 든 휴지통 사진만 꺼낸다.
 * 맨 위 폴더는 원래 위 폴더가 살아 있으면 그 자리의 원래 순서로, 아니면 위로 따라 올라가 처음 만나는 살아 있는 폴더(없으면 맨 위)의 맨 뒤로 간다.
 * 그 자리에 같은 이름이 있으면 묻지 않고 번호를 붙인다(소유자 결정 2026-12-29). 하위 폴더는 자리와 이름이 그대로다.
 * 지우는 중인 사진이 있으면 409 `photo_purging`이다. 원본이 이미 없을 수 있다.
 */
async function planRestore(db: D1Database, id: string, { confirmed_photo_count, confirmed_folder_count }: Counted): Promise<RestorePlan> {
  const top = await db.prepare(TRASHED_TOP).bind(id).first<FolderRow>();
  if (top === null) throw new ApiError(404, "folder_not_found", { folder_ids: [id] });
  const trashChangeId = top.trash_change_id as string;
  const original = top.parent_id as string | null;
  const [group, photos, locked, up] = await db.batch<FolderRow>([
    db.prepare("SELECT * FROM folders WHERE trash_change_id = ?").bind(trashChangeId),
    db.prepare(`SELECT count(*) AS n FROM photos p WHERE ${IN_TRASHED_FOLDER("?1")}`).bind(trashChangeId),
    db.prepare(`SELECT p.id FROM photos p WHERE ${IN_TRASHED_FOLDER("?1")} AND p.purge_run_id IS NOT NULL`).bind(trashChangeId),
    db
      .prepare(
        `WITH RECURSIVE up (at) AS (
           SELECT ?1 WHERE ?1 IS NOT NULL
           UNION SELECT f.parent_id FROM up JOIN folders f ON f.id = up.at WHERE f.deleted_at IS NOT NULL AND f.parent_id IS NOT NULL)
         SELECT f.id FROM up JOIN folders f ON f.id = up.at AND f.${LIVE_FOLDER}`,
      )
      .bind(original),
  ]);
  purging(locked!.results as unknown as { id: string }[]);
  const rows = group!.results;
  const photoCount = photos!.results[0]!.n as number;
  if (photoCount !== confirmed_photo_count || rows.length !== confirmed_folder_count) {
    throw new ApiError(409, "confirmation_required", { photo_count: photoCount, folder_count: rows.length });
  }
  const parent = (up!.results[0]?.id as string | undefined) ?? null;
  const [siblings, last] = await db.batch<{ name: string; n: number }>([
    db.prepare(`SELECT name FROM folders WHERE parent_id IS ? AND ${LIVE_FOLDER}`).bind(parent),
    db.prepare(`SELECT ${LAST_ORDER} AS n`).bind(parent),
  ]);
  const lastOrder = parent === original ? null : last!.results[0]!.n;
  const taken = new Set(siblings!.results.map(({ name }) => name));
  const before = Object.fromEntries(rows.map((row) => [row.id as string, folderValue(row)]));
  const after = Object.fromEntries(
    rows.map((row) => [row.id as string, { ...folderValue(row), deleted_at: null, trash_change_id: null }]),
  );
  after[id] = {
    ...after[id]!,
    parent_id: parent,
    name: freeName(top.name as string, taken),
    sort_order: lastOrder === null ? (top.sort_order as number) : lastOrder + 1,
  };
  return { trashChangeId, before, after, photoCount, parent, lastOrder };
}

/**
 * 계획을 쓴다. 기록은 묶음의 폴더가 계획과 같고(자리, 이름, 묶음 표시), 꺼낼 사진 수가 그대로이며 지우는 중인 사진이 없고,
 * 들어갈 자리가 살아 있고 맨 뒤에 둘 때는 그 자리의 맨 뒤 순서가 그대로일 때만 남는다. 아니면 아무것도 바뀌지 않고 다시 계획한다.
 * 사진을 먼저 꺼내고(묶음 표시로 찾는다) 폴더를 살린다. 그 자리에 같은 이름이 그사이 생기면 유니크 인덱스가 막아 다시 계획한다.
 */
async function writeRestore(db: D1Database, id: string, request: ChangeRequest, plan: RestorePlan) {
  const now = nowUtc();
  const meta = { folder_id: id, trash_change_id: plan.trashChangeId };
  const before = JSON.stringify({ folders: plan.before, ...meta });
  const after = JSON.stringify({ folders: plan.after, ...meta });
  try {
    await db.batch([
      db
        .prepare(
          `INSERT INTO person_changes (change_id, action, before_json, after_json, changed_at)
           SELECT ?1, '${FOLDER_RESTORE}', ?2, ?3, ?4
           WHERE NOT EXISTS (SELECT 1 FROM json_each(?2, '$.folders') t LEFT JOIN folders f ON f.id = t.key
               WHERE f.id IS NULL OR f.trash_change_id IS NOT ?5 OR f.parent_id IS NOT t.value ->> 'parent_id'
                 OR f.name IS NOT t.value ->> 'name' OR f.sort_order IS NOT t.value ->> 'sort_order')
             AND (SELECT count(*) FROM folders WHERE trash_change_id = ?5) = (SELECT count(*) FROM json_each(?2, '$.folders'))
             AND (SELECT count(*) FROM photos p WHERE ${IN_TRASHED_FOLDER("?5")}) = ?6
             AND NOT EXISTS (SELECT 1 FROM photos p WHERE ${IN_TRASHED_FOLDER("?5")} AND p.purge_run_id IS NOT NULL)
             AND (?7 IS NULL OR ?7 IN (${LIVE_FOLDER_IDS}))
             AND (?8 IS NULL OR (SELECT ifnull(max(sort_order), -1) FROM folders WHERE parent_id IS ?7) = ?8)
             AND ${UNUSED_ID}`,
        )
        .bind(request.id, before, after, now, plan.trashChangeId, plan.photoCount, plan.parent, plan.lastOrder),
      recordRequest(db, request, id, now),
      ...restorePhotosIn(db, request.id, now, plan.trashChangeId),
      ...folderWrites("after_json").map((sql) => db.prepare(sql).bind(request.id, null, "{}", now)),
    ]);
  } catch (error) {
    if (!isNameConflict(error)) throw error;
  }
}

/**
 * 블로그 글 주소를 쓴다. 첫 문장이 기록을 남기는데, 폴더가 살아 있고 붙일 때는 여행 폴더일 때만이다. 빼기는 어느 폴더에서나 된다.
 * 지금 주소는 쓰는 문장이 그 순간에 읽어 기록에 담아서, 그사이 다른 기기가 바꿨어도 되돌리면 바로 앞의 주소로 돌아간다.
 * 같은 주소여도 기록을 남긴다. 다시 보낸 요청이 처음과 같은 답을 받는다. 기록을 남기지 못했으면 까닭을 찾아 알린다.
 */
async function writeBlogUrl(db: D1Database, id: string, request: ChangeRequest, url: string | null) {
  const now = nowUtc();
  const blog = (value: string) => `json_object('folder_blogs', json_object(f.id, json_object('blog_url', ${value})))`;
  const results = await db.batch<{ live: 0 | 1; trip: 0 | 1; recorded: 0 | 1 }>([
    db
      .prepare(
        `INSERT INTO person_changes (change_id, action, before_json, after_json, changed_at)
         SELECT ?1, '${FOLDER_BLOG}', ${blog("f.blog_url")}, ${blog("?3")}, ?4 FROM folders f
         WHERE f.id = ?2 AND f.${LIVE_FOLDER} AND (?3 IS NULL OR ${IS_TRIP}) AND ${UNUSED_ID}`,
      )
      .bind(request.id, id, url, now, TRIP_FOLDER_NAME),
    recordRequest(db, request, id, now),
    ...folderWrites("after_json").map((sql) => db.prepare(sql).bind(request.id, null, "{}", now)),
    db
      .prepare(
        `SELECT f.${LIVE_FOLDER} AS live, ${IS_TRIP} AS trip,
           EXISTS (SELECT 1 FROM person_changes WHERE change_id = ?1) AS recorded
         FROM folders f WHERE f.id = ?2`,
      )
      .bind(request.id, id, url, now, TRIP_FOLDER_NAME),
  ]);
  const found = results.at(-1)!.results[0];
  if (found === undefined || found.live === 0) throw new ApiError(404, "folder_not_found", { folder_ids: [id] });
  if (found.recorded === 1) return;
  if (found.trip === 0) throw new ApiError(409, "folder_not_trip");
  throw new ApiError(409, "write_conflict");
}

/** 블로그 글 주소를 바꾼 결과. `blog_url`은 이 요청이 쓴 값이다(뺐으면 null). */
async function blogChange(db: D1Database, changeId: string) {
  type Found = { folder_id: string; blog_url: string | null; undone_at: string | null };
  const found = (await db
    .prepare(
      `SELECT t.key AS folder_id, t.value ->> 'blog_url' AS blog_url, c.undone_at
       FROM person_changes c, json_each(c.after_json, '$.folder_blogs') t WHERE c.change_id = ?`,
    )
    .bind(changeId)
    .first<Found>())!;
  return { change_id: changeId, folder_id: found.folder_id, blog_url: found.blog_url, undone: found.undone_at !== null };
}

/** 폴더 기록 하나로 만든 응답의 공통 부분. 처음 응답과 다시 보낸 요청의 응답이 같은 모양이다. */
async function readFolderChange(db: D1Database, changeId: string) {
  type Found = { after_json: string; undone_at: string | null; photo_count: number };
  const found = (await db
    .prepare(
      `SELECT c.after_json, c.undone_at, (SELECT count(*) FROM photo_changes WHERE change_id = ?1) AS photo_count
       FROM person_changes c WHERE c.change_id = ?1`,
    )
    .bind(changeId)
    .first<Found>())!;
  type Logged = { folders: Record<string, FolderValue>; folder_id?: string; trash_change_id?: string };
  return {
    after: JSON.parse(found.after_json) as Logged,
    photoCount: found.photo_count,
    undone: found.undone_at !== null,
  };
}

/** 지운 결과. 처음 응답과 다시 보낸 요청의 응답이 같은 모양이다. */
async function removal(db: D1Database, changeId: string) {
  const { after, photoCount, undone } = await readFolderChange(db, changeId);
  const [removedId, removed] = Object.entries(after.folders).find(([, value]) => value.deleted_at !== null)!;
  return {
    change_id: changeId,
    folder_id: removedId,
    /** 옮긴 사진의 수. 되돌릴 때 이 수를 확인받는다(`POST /changes/:id/undo`의 `confirmed_count`). */
    photo_count: photoCount,
    folder_count: Object.keys(after.folders).length - 1,
    /** 하위 폴더가 올라간 자리. null이면 맨 위다. */
    parent_id: removed.parent_id,
    /** 사진이 들어간 폴더. 맨 위 폴더를 지웠으면 받은 편지함이다. */
    photo_folder_id: removed.parent_id ?? INBOX_FOLDER_ID,
    undone,
  };
}

/** 휴지통으로 보낸 결과. `photo_count`는 이번에 휴지통에 넣은 사진 수이고, 되돌릴 때 이 수를 확인받는다. */
async function trashing(db: D1Database, changeId: string) {
  const { after, photoCount, undone } = await readFolderChange(db, changeId);
  return {
    change_id: changeId,
    folder_id: after.folder_id!,
    photo_count: photoCount,
    folder_count: Object.keys(after.folders).length,
    undone,
  };
}

/**
 * 복구한 결과. `parent_id`와 `name`은 맨 위 폴더가 들어간 자리와 이름이다(겹치면 번호가 붙는다).
 * `purged_count`는 그 묶음이 처음 버린 사진 중 이미 완전히 지운 수다. 앱이 "n장은 이미 완전히 지워졌어요"를 알린다.
 */
async function restoring(db: D1Database, changeId: string) {
  const { after, photoCount, undone } = await readFolderChange(db, changeId);
  const top = after.folders[after.folder_id!]!;
  const purged = (await db
    .prepare("SELECT count(*) AS n FROM photo_changes WHERE change_id = ? AND photo_id NOT IN (SELECT id FROM photos)")
    .bind(after.trash_change_id!)
    .first<{ n: number }>())!.n;
  return {
    change_id: changeId,
    folder_id: after.folder_id!,
    photo_count: photoCount,
    folder_count: Object.keys(after.folders).length,
    parent_id: top.parent_id,
    name: top.name,
    purged_count: purged,
    undone,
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
  /** 휴지통의 폴더 칸(`TRASHED_FOLDERS`). 수십 개 안쪽이라 나눠 주지 않는다. 칸에 든 사진은 휴지통 사진의 `trash_folder_id`로 가린다. */
  .get("/trash", async (c) => {
    const { results } = await c.env.DB.prepare(TRASHED_FOLDERS).all();
    return c.json({ items: results });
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
    const body = await parseBody(c.req.raw, countedBody);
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
  /**
   * 안의 것까지 휴지통으로. 폴더와 그 아래 살아 있는 폴더 전부에 지운 시각과 묶음 표시(이 change_id)를 적고, 그 안의 휴지통 밖 사진을 모두 휴지통에 넣는다.
   * 폴더의 자리와 이름은 그대로라 복구하면 원래 모양이다. 이미 휴지통에 있던 사진과 먼저 따로 버린 하위 폴더 칸은 건드리지 않는다.
   * 휴지통에는 폴더 한 칸으로 보인다(`GET /folders/trash`). 확인한 수가 다르면 409 `confirmation_required`에 지금 수를 준다.
   * 받은 편지함은 버릴 수 없다(400 `folder_not_removable`). `POST /changes/:id/undo`로 되돌린다.
   */
  .post("/:id/trash", async (c) => {
    const db = c.env.DB;
    const id = c.req.param("id");
    const body = await parseBody(c.req.raw, countedBody);
    if (id === INBOX_FOLDER_ID) throw new ApiError(400, "folder_not_removable");
    const request = await changeRequest(c.req, body.change_id, { ...body, change_id: undefined });
    return c.json(
      await personOnce(
        db,
        request,
        () => retrying(db, request.id, async () => writeTrash(db, id, request, await planTrash(db, id, body))),
        trashing,
      ),
    );
  })
  /**
   * 휴지통의 폴더 칸을 복구한다. `:id`는 칸의 맨 위 폴더다. 묶음의 폴더를 모두 살리고 그 묶음이 버린 사진만 꺼낸다.
   * 묶음보다 먼저 버린 사진과 그 뒤 하나씩 꺼낸 사진은 건드리지 않는다. 이미 완전히 지운 사진은 `purged_count`로 알린다.
   * 원래 위 폴더가 지워졌으면 살아 있는 가장 가까운 위(없으면 맨 위)의 맨 뒤로 가고, 같은 이름이 있으면 번호를 붙인다.
   * 꺼낸 사진의 비우기 요청은 취소된다. 지우는 중인 사진이 있으면 아무것도 바꾸지 않고 409 `photo_purging`이다.
   * 칸의 맨 위 폴더가 아니면 404 `folder_not_found`다. `POST /changes/:id/undo`로 되돌리면 다시 같은 칸으로 휴지통에 든다.
   */
  .post("/:id/restore", async (c) => {
    const db = c.env.DB;
    const id = c.req.param("id");
    const body = await parseBody(c.req.raw, countedBody);
    const request = await changeRequest(c.req, body.change_id, { ...body, change_id: undefined });
    return c.json(
      await personOnce(
        db,
        request,
        () => retrying(db, request.id, async () => writeRestore(db, id, request, await planRestore(db, id, body))),
        restoring,
      ),
    );
  })
  /**
   * 사진이 남지 않은 폴더 칸을 휴지통에서 뺀다. 앱이 칸을 비운 뒤(`POST /photos/purge`) 남은 사진이 0장이면 부른다.
   * 묶음 표시만 비우고 폴더 줄은 지운 채 남는다(원본을 지우는 길이 아니다). 되돌리지 않는다.
   * 남은 사진이 있으면 409 `trash_folder_not_empty`에 남은 수를 준다. 칸의 맨 위 폴더가 아니거나 이미 뺐으면 404 `folder_not_found`다.
   */
  .post("/:id/trash/clear", async (c) => {
    const db = c.env.DB;
    const id = c.req.param("id");
    const changeId = `folder:${crypto.randomUUID()}`;
    const marked = (value: string) => `json_object('folders', json_group_object(g.id, json_object('trash_change_id', ${value})))`;
    const [remaining, recorded] = await db.batch<{ n: number }>([
      db
        .prepare(`SELECT (SELECT count(*) FROM photos p WHERE ${IN_TRASHED_FOLDER("t.trash_change_id")}) AS n FROM (${TRASHED_TOP}) t`)
        .bind(id),
      db
        .prepare(
          `INSERT INTO person_changes (change_id, action, before_json, after_json, changed_at)
           SELECT ?1, '${FOLDER_TRASH_CLEAR}', ${marked("g.trash_change_id")}, ${marked("NULL")}, ?3
           FROM (${TRASHED_TOP.replace("f.id = ?", "f.id = ?2")}) t JOIN folders g ON g.trash_change_id = t.trash_change_id
           WHERE NOT EXISTS (SELECT 1 FROM photos p WHERE ${IN_TRASHED_FOLDER("t.trash_change_id")})
           GROUP BY t.id HAVING count(*) > 0`,
        )
        .bind(changeId, id, nowUtc()),
      db
        .prepare(
          `UPDATE folders SET trash_change_id = NULL
           WHERE id IN (SELECT t.key FROM person_changes c, json_each(c.before_json, '$.folders') t WHERE c.change_id = ?1)`,
        )
        .bind(changeId),
    ]);
    const left = remaining!.results[0];
    if (left === undefined) throw new ApiError(404, "folder_not_found", { folder_ids: [id] });
    if (left.n > 0) throw new ApiError(409, "trash_folder_not_empty", { photo_count: left.n });
    // 같은 트랜잭션이라 남은 사진이 없으면 기록도 남는다.
    if (recorded!.meta.changes === 0) throw new ApiError(409, "write_conflict");
    return c.json({ folder_id: id, cleared: true });
  })
  /**
   * 여행 폴더의 블로그 글 주소를 붙이고, 바꾸고, 뺀다(`url`이 null). 붙이기와 바꾸기는 여행 폴더에서만 되고 아니면 409 `folder_not_trip`이다.
   * 여행 밖으로 나간 폴더(위 폴더를 지웠거나 `여행`의 이름을 바꿈)의 주소는 그대로 두고, 빼기만 된다.
   * 주소가 규칙에 맞지 않으면 400 `blog_url_invalid`, 지운 폴더는 404다. `POST /changes/:id/undo`로 되돌리고,
   * 그 뒤에 주소가 바뀌었거나 폴더를 지웠으면 409 `changed_later`에 그 폴더를 `folder_ids`로 준다.
   * 다른 기기는 `/sync`가 폴더를 통째로 다시 줘서 받는다(sync.ts의 `folderLogged`).
   */
  .patch("/:id/blog_url", async (c) => {
    const db = c.env.DB;
    const id = c.req.param("id");
    const { change_id, url } = await parseBody(c.req.raw, blogBody);
    const request = await changeRequest(c.req, change_id, { url });
    return c.json(await personOnce(db, request, () => writeBlogUrl(db, id, request, url), blogChange));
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

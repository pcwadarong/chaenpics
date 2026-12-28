import { ApiError } from "./errors.ts";
import { FOLDER_REMOVE, FOLDER_RESTORE, FOLDER_UNDOABLE, folderWrites, isNameConflict, REVIVED_FOLDER_IDS, revivedNames } from "./folderChanges.ts";
import { PAGE_SIZE } from "./page.ts";
import { PERSON_UNDO_BLOCKED, PERSON_UNDO_STATUS, PERSON_UNDOABLE, personWrites } from "./people.ts";
import { findPhotos, findRemainingPhotos, IN_TRASHED_FOLDER, LIST_COLUMNS, LIVE_FOLDER_IDS, toPhoto } from "./photo.ts";
import { UNDO_SIMILAR } from "./similar.ts";
import { nowUtc } from "./validate.ts";

/** 변경 기록으로 바꾸고 되돌릴 수 있는 컬럼. 아래 SQL은 이 목록으로만 만든다. */
const COLUMNS = [
  "folder_id",
  "favorite",
  "film_stock",
  "roll_no",
  "taken_at_override",
  "location_override",
  "place_name",
  "place_detail",
  "deleted_at",
  "live_video_off_at",
  "edit_json",
] as const;

type Action = "edit" | "trash" | "restore" | "live_off" | "live_on";
type Target = { id: string; after: Record<string, string | number | null> };

/**
 * 이미 그 상태인 사진은 건너뛴다. 다시 휴지통에 넣어도 30일을 처음부터 세지 않는다.
 * 라이브 포토의 영상은 R2에 남아 있는 동안만 끄고 켠다. 끈 뒤 30일이 지나 지운 영상은 다시 켤 수 없다.
 */
const ONLY_IF: Record<Action, string> = {
  edit: "TRUE",
  trash: "p.deleted_at IS NULL",
  restore: "p.deleted_at IS NOT NULL",
  live_off: "p.live_video_key IS NOT NULL AND p.live_video_off_at IS NULL",
  live_on: "p.live_video_key IS NOT NULL AND p.live_video_off_at IS NOT NULL",
};

/**
 * 쓰는 트랜잭션에서 모든 대상에 거는 조건. 하나라도 어기면 아무것도 쓰지 않고 요청도 남기지 않는다.
 * `sql`은 `data`(JSON)를 받을 자리를 받아 조건을 만든다. 사진마다 다른 값을 견줄 때(편집의 `if_edit_json`) `data`에 담는다.
 */
export type Guard = { data: string; sql: (data: string) => string };

/**
 * 동작마다 늘 거는 조건. `ids`는 사진 id의 JSON 배열이다.
 * 다시 켜기: 영상을 이미 지운 사진이 섞이면 거절한다. 확인을 쓰기 밖에서 하면 그 사이에 영상이 지워졌을 때 바뀐 것 없는 200이 된다.
 */
const ALL_OF: Partial<Record<Action, (ids: string) => string>> = {
  live_on: (ids) => `NOT EXISTS (SELECT 1 FROM json_each(${ids}) m JOIN photos q ON q.id = m.value
    WHERE q.live_video_off_at IS NOT NULL AND q.live_video_key IS NULL)`,
};

/** `keys`(JSON 객체)에 있는 컬럼만 골라, 사진의 지금 값으로 JSON을 만든다. */
const currentValues = (keys: string) => `(
  SELECT json_group_object(key, CASE key ${COLUMNS.map((c) => `WHEN '${c}' THEN p.${c}`).join(" ")} END)
  FROM json_each(${keys})
)`;

/**
 * 하루 메모의 변경은 `photo_changes.photo_id` 자리에 `day:2026-10-02`처럼 남긴다. 사진과 같은 표에 있어야 되돌리기,
 * 다시 보내기, `revision`이 함께 따라온다. 사진 id는 서버가 만든 UUID라 겹치지 않는다.
 */
export const DAY = "day:";
export const isDay = (id: string) => `${id} GLOB '${DAY}*'`;

/** 조건이 없으면 늘 참이다. 받을 자리는 늘 써야 한다. 쓰지 않는 자리에 값을 넘기면 D1이 문장을 거절한다. */
const guardOn = (guard: Guard | undefined, slot: string) => (guard === undefined ? `${slot} IS NULL` : guard.sql(slot));

/** 바꿀 대상. 앱이 보낸 사진 id가 `day:`로 시작해도 날짜로 읽지 않도록 둘을 나눠 받는다. */
type AttachedTarget = { photoIds: string[] } | { day: string };
const recordIds = (target: AttachedTarget) => ("day" in target ? [DAY + target.day] : target.photoIds);

/** 응답에는 기록의 `day:` 글자를 내보내지 않는다. 하루 메모의 변경은 늘 하루에 한 줄이다. */
const describeTargets = (ids: string[]) =>
  ids[0]?.startsWith(DAY) ? { photo_ids: [], day: ids[0].slice(DAY.length) } : { photo_ids: ids };

/**
 * 사진이나 하루에 딸린 정보. 변경 기록에는 테이블 이름 아래에 행의 id마다 값을 담고, 없는 행은 null이다.
 * 예: `{"photo_tags": {"tag-sea": null}}` → `{"photo_tags": {"tag-sea": {}}}`는 바다 태그를 붙인 기록이다.
 * `owner`는 변경 기록의 `photo_id`에서 그 행의 주인 컬럼을 얻는 SQL이다. 아래 SQL은 이 목록으로만 만든다.
 */
const ATTACHED = {
  memos: {
    key: "id",
    owner: {
      target_kind: (id: string) => `iif(${isDay(id)}, 'day', 'photo')`,
      target_id: (id: string) => `iif(${isDay(id)}, substr(${id}, ${DAY.length + 1}), ${id})`,
    },
    columns: ["body", "updated_at"],
  },
  links: { key: "id", owner: { photo_id: (id: string) => id }, columns: ["url", "label", "app"] },
  photo_tags: { key: "tag_id", owner: { photo_id: (id: string) => id }, columns: [] as string[] },
} as const;

export type AttachedTable = keyof typeof ATTACHED;
const ATTACHED_TABLES = Object.keys(ATTACHED) as AttachedTable[];

/** 주인 컬럼의 이름과, 변경 기록의 `id`에서 얻은 값. 순서가 같다. */
const ownerColumns = (table: AttachedTable) => Object.keys(ATTACHED[table].owner);
const ownerValues = (table: AttachedTable, id: string) => Object.values(ATTACHED[table].owner).map((value) => value(id));

/** `a`가 가리키는 행. 주인까지 맞아야 다른 사진이나 다른 날의 행을 건드리지 않는다. */
const sameRow = (table: AttachedTable, id: string) =>
  [`r.${ATTACHED[table].key} = a.key`, ...ownerColumns(table).map((c, i) => `r.${c} = ${ownerValues(table, id)[i]}`)].join(" AND ");

/**
 * 요청한 사진이 모두 있고 지우는 중인 사진이 없는지. 날짜는 사진이 없어도 된다.
 * 쓰기와 같은 트랜잭션에서 봐야 그 사이에 바뀔 수 없다.
 */
export const allChangeable = (ids: string) => `NOT EXISTS (
  SELECT 1 FROM json_each(${ids}) m LEFT JOIN photos q ON q.id = m.value
  WHERE NOT ${isDay("m.value")} AND (q.id IS NULL OR q.purge_run_id IS NOT NULL))`;

/**
 * 비슷한 사진 묶음에서 지울 때 묶음마다 지킬 것. `keep`이 남길 사진이고, null이면 사용자가 남길 사진까지 골라 묶음 전체를 지운다.
 * `group`이 null이면 `keep`이 든 묶음이다(한 묶음만 보내던 `keep_photo_id`).
 */
export type KeptGroup = { group: string | null; keep: string | null; ids: string[] };

/**
 * 묶음마다 남길 사진이 휴지통 밖에 있고, 그 묶음의 지울 사진이 모두 `besideKept`이고, 요청의 어느 사진도 남길 사진의 짝이 아닌지.
 * `groups`가 빈 목록이면 묶음에서 온 요청이 아니므로 늘 참이다. 쓰기와 같은 트랜잭션에서 봐야 그 사이에 남길 사진이 휴지통으로 가거나
 * 묶음을 다시 계산해도 막힌다. 한 묶음의 남길 사진의 짝이 다른 묶음의 지울 사진이면, 짝만 지워져 남길 칸이 갈라진다.
 */
const keepsPhoto = (ids: string, groups: string) => `(
  NOT EXISTS (SELECT 1 FROM json_each(${groups}) g WHERE g.value ->> 'keep' IS NOT NULL
    AND NOT EXISTS (SELECT 1 FROM photos k WHERE k.id = g.value ->> 'keep' AND k.deleted_at IS NULL))
  AND NOT EXISTS (SELECT 1 FROM json_each(${groups}) g, json_each(g.value, '$.ids') m
    WHERE NOT EXISTS (${besideKept("g.value ->> 'group'", "g.value ->> 'keep'", "m.value")}))
  AND NOT EXISTS (${keptPairs(ids, groups)}))`;

/**
 * 지울 사진 중 어느 묶음의 남길 사진과 `bundle_id`가 같은 사진.
 * 남길 사진의 짝 목록을 한 번 만들어 견준다. 묶음과 지울 사진을 곱으로 견주면 묶음 1,000개에 5,000장이면 500만 번이다.
 */
const keptPairs = (ids: string, groups: string) => `
  SELECT x.id FROM json_each(${ids}) m JOIN photos x ON x.id = m.value
  WHERE x.bundle_id IN (SELECT k.bundle_id FROM json_each(${groups}) g JOIN photos k ON k.id = g.value ->> 'keep'
    WHERE k.bundle_id IS NOT NULL)`;

/**
 * 남길 사진과 함께 지울 수 있는 사진: 같은 묶음의 구성원, 또는 그 구성원과 `bundle_id`가 같은 사진(RAW와 JPEG 짝).
 * 묶음에는 짝 중 표지 한 장만 들어가서, 짝을 받지 않으면 지운 칸의 RAW가 홀로 남는다.
 * 남길 사진의 짝은 구성원이어도 받지 않는다. 남길 칸이 갈라진다.
 * 남길 사진이 없으면(`keep`이 null) `group`의 구성원과 그 짝이다.
 * `a`는 두 경우를 나눠 찾는다. 한 조건(CASE)으로 쓰면 색인을 못 써서 지울 사진마다 구성원 전체를 훑는다.
 */
const besideKept = (group: string, keep: string, photo: string) => `
  SELECT 1 FROM photos x, similar_members a JOIN similar_members b ON b.group_id = a.group_id JOIN photos y ON y.id = b.photo_id
  WHERE x.id = ${photo}
    AND a.rowid IN (
      SELECT rowid FROM similar_members WHERE ${keep} IS NULL AND group_id = ${group}
      UNION ALL SELECT rowid FROM similar_members WHERE photo_id = ${keep} AND (${group} IS NULL OR group_id = ${group}))
    AND (b.photo_id = x.id OR y.bundle_id = x.bundle_id)
    AND NOT EXISTS (SELECT 1 FROM photos k WHERE k.id = ${keep} AND k.bundle_id = x.bundle_id)`;

type Source = "before_json" | "after_json";

/** 기록대로 쓴 뒤의 값. 기록의 JSON에 없는 컬럼은 지금 값이다. 키가 없는 것과 값이 null인 것은 다르다. */
const nextValue = (source: Source, photo: string, column: (typeof COLUMNS)[number]) =>
  `CASE WHEN json_type(c.${source}, '$.${column}') IS NULL THEN ${photo}.${column}
    ELSE json_extract(c.${source}, '$.${column}') END`;

/** 휴지통에서 나오면 "비우기" 요청도 취소한다. 다시 버렸을 때 30일을 새로 센다. */
const writeValues = (source: Source) => `
  UPDATE photos SET ${COLUMNS.map((column) => `${column} = ${nextValue(source, "photos", column)}`).join(", ")},
    purge_requested_at = CASE WHEN (${nextValue(source, "photos", "deleted_at")}) IS NOT NULL THEN purge_requested_at END,
    purge_error = CASE WHEN (${nextValue(source, "photos", "deleted_at")}) IS NOT NULL THEN purge_error END
  FROM photo_changes c
  WHERE c.change_id = ?1 AND c.photo_id = photos.id`;

/**
 * 사진이 들어오거나 나가는 폴더의 시각을 바꾼다. 휴지통에 있는 사진은 어느 폴더에도 없는 것으로 본다.
 * 동시에 온 요청이 늦게 실행돼도 시각이 뒤로 가지 않는다.
 * 지금 값과 비교하므로 `writeValues`보다 먼저 실행해야 한다. `claimed`를 주면 이번 되돌리기가 표시한 기록만 본다.
 */
const touchFolders = (source: Source, claimed: "" | "AND c.undone_at = ?3" = "") => `
  WITH moved (old_folder, new_folder) AS (
    SELECT CASE WHEN p.deleted_at IS NULL THEN p.folder_id END,
      CASE WHEN (${nextValue(source, "p", "deleted_at")}) IS NULL THEN ${nextValue(source, "p", "folder_id")} END
    FROM photo_changes c JOIN photos p ON p.id = c.photo_id
    WHERE c.change_id = ?1 ${claimed}
  )
  UPDATE folders SET updated_at = max(updated_at, ?2) WHERE id IN (
    SELECT old_folder FROM moved WHERE old_folder IS NOT new_folder
    UNION SELECT new_folder FROM moved WHERE old_folder IS NOT new_folder)`;

/** 앱이 정한 변경 id로 온 요청. `fingerprint`가 같으면 같은 요청이다. */
export type ChangeRequest = { id: string; fingerprint: string };

/**
 * 앱이 정한 id로 온 요청마다 `photo_changes`에 한 줄을 더 남긴다. 바뀐 것이 없는 요청도 다시 왔을 때 알아볼 수 있다.
 * `change_id` 앞에 이 글자를 붙여서, 사진의 기록을 읽고 되돌리는 SQL에는 걸리지 않는다.
 */
const REQUEST = "'request:' || ?1";

/**
 * 이미 있는 id면 기본 키가 겹쳐 트랜잭션 전체가 실패한다. 뒤의 문장이 예전 기록대로 다시 써서 나중 변경을 덮는 일을 막으므로,
 * 쓰기보다 먼저 실행해야 하고 `ON CONFLICT`를 붙이면 안 된다.
 * 거절할 요청은 남기지 않는다. 앱이 같은 id로 고쳐서 다시 보낼 수 있다.
 */
const recordRequest = (required: RequiredRow | undefined, guard: Guard | undefined, linkedGuard: string) => `
  INSERT INTO photo_changes (change_id, photo_id, action, before_json, after_json, changed_at)
  SELECT ${REQUEST}, '', 'request', '{}', json_object('fingerprint', ?2, 'photo_id', ?3 ->> '$[0]'), ?4
  WHERE EXISTS (SELECT 1 FROM photo_changes WHERE change_id = ${REQUEST}) OR (${allChangeable("?3")} AND ${linkedGuard}
    AND ${guardOn(guard, "?7")}
    AND ${keepsPhoto("?3", "?6")}
    AND ${required === undefined ? "?5 IS NULL" : `EXISTS (SELECT 1 FROM ${required.table} WHERE id = ?5)`})`;

/** 바꾸려면 쓰는 순간에도 있어야 하는 메모나 링크. */
type RequiredRow = { table: "memos" | "links"; id: string };

/**
 * 사진의 변경과 한 트랜잭션에 쓰는 사진 밖의 기록. 인물 탭의 이름 붙이기와 합치기가 쓴다(routes/people.ts).
 * `first`의 첫 문장이 같은 change_id로 기록을 남기고, 나머지 문장과 사진의 기록은 그 기록이 있을 때만 쓴다.
 * 그래서 그 기록을 남기지 못하면 사진도 바뀌지 않는다.
 */
export type Linked = {
  first: (changeId: string, now: string) => D1PreparedStatement[];
  /** 사진의 기록을 남기는 문장에 함께 거는 조건. `?1`이 change_id다. */
  guard: string;
  /** 사진의 태그를 쓴 뒤에 실행한다. */
  last: (changeId: string) => D1PreparedStatement[];
};

type RunOptions = {
  confirmedCount: number | undefined;
  request: ChangeRequest | undefined;
  required?: RequiredRow | undefined;
  linked?: Linked | undefined;
  /** 묶음에서 지울 때 묶음마다 지킬 것(`KeptGroup`)의 JSON. `statements`의 첫 문장도 `keepsPhoto`를 조건으로 가져야 한다. */
  keep?: string | undefined;
  /** 요청을 남기는 문장에 함께 거는 조건. `statements`의 첫 문장도 같은 조건을 가져야 한다. */
  guard?: Guard | undefined;
};

/**
 * 바꾸기 전에 지킬 것을 한곳에서 확인한다. 사진이 있는지는 부르는 쪽이 먼저 보고, 쓰는 트랜잭션에서 한 번 더 본다.
 * 그 사이에 휴지통 비우기가 지웠으면 `allChangeable`이 쓰기를 막는데, 여기서 알리지 않으면 바뀐 것이 없는 200이 된다.
 * `statements`의 첫 문장은 `photo_changes`에 기록하고, 나머지는 그 기록대로 쓴다.
 * 여러 장이면 사용자가 확인한 장 수가 실제 대상 수와 같아야 실행한다(AGENTS.md 0-6).
 * 지우는 중인 사진이 섞여 있으면 아무것도 바꾸지 않는다. 첫 문장이 `allChangeable`을 조건으로 가져야 한다.
 */
async function runChange(
  db: D1Database,
  ids: string[],
  { confirmedCount, request, required, linked, keep, guard }: RunOptions,
  statements: (changeId: string, now: string) => D1PreparedStatement[],
) {
  if (ids.length > 1 && confirmedCount !== ids.length) {
    throw new ApiError(409, "confirmation_required", { target_count: ids.length });
  }
  const changeId = request?.id ?? crypto.randomUUID();
  const now = nowUtc();
  const first = linked?.first(changeId, now) ?? [];
  const [purging, missing, kept, ...results] = await db.batch<{ id: string }>([
    db
      .prepare("SELECT id FROM photos WHERE purge_run_id IS NOT NULL AND id IN (SELECT value FROM json_each(?))")
      .bind(JSON.stringify(ids)),
    db
      .prepare(`SELECT value AS id FROM json_each(?) WHERE NOT ${isDay("value")} AND value NOT IN (SELECT id FROM photos)`)
      .bind(JSON.stringify(ids)),
    // 남길 사진이 없으면 missing, 휴지통에 있으면 trashed, 같은 묶음이 아니거나 남길 사진의 짝인 지울 사진이면 apart다.
    db
      .prepare(
        `SELECT g.value ->> 'keep' AS id, 'missing' AS problem FROM json_each(?2) g
           WHERE g.value ->> 'keep' IS NOT NULL AND g.value ->> 'keep' NOT IN (SELECT id FROM photos)
         UNION ALL SELECT p.id, 'trashed' FROM json_each(?2) g JOIN photos p ON p.id = g.value ->> 'keep' WHERE p.deleted_at IS NOT NULL
         UNION ALL SELECT m.value, 'apart' FROM json_each(?2) g, json_each(g.value, '$.ids') m
           WHERE NOT EXISTS (${besideKept("g.value ->> 'group'", "g.value ->> 'keep'", "m.value")})
         UNION SELECT id, 'apart' FROM (${keptPairs("?1", "?2")})`,
      )
      .bind(JSON.stringify(ids), keep ?? "[]"),
    ...first,
    ...(request === undefined
      ? []
      : [
          db
            .prepare(recordRequest(required, guard, linked?.guard ?? "TRUE"))
            .bind(changeId, request.fingerprint, JSON.stringify(ids), now, required?.id ?? null, keep ?? "[]", guard?.data ?? null),
        ]),
    ...statements(changeId, now),
    ...(linked?.last(changeId) ?? []),
  ]);
  if (purging!.results.length > 0) {
    throw new ApiError(409, "photo_purging", { photo_ids: purging!.results.map(({ id }) => id) });
  }
  if (missing!.results.length > 0) {
    throw new ApiError(404, "photo_not_found", { photo_ids: missing!.results.map(({ id }) => id) });
  }
  const problems = kept!.results as { id: string; problem: "missing" | "trashed" | "apart" }[];
  const having = (problem: string) => problems.filter((row) => row.problem === problem).map(({ id }) => id);
  if (having("missing").length > 0) throw new ApiError(404, "photo_not_found", { photo_ids: having("missing") });
  if (having("trashed").length > 0) throw new ApiError(409, "kept_photo_trashed", { photo_ids: having("trashed") });
  if (having("apart").length > 0) throw new ApiError(409, "not_in_group", { photo_ids: having("apart") });
  const changedCount = results[first.length + (request === undefined ? 0 : 1)]!.meta.changes;
  return { change_id: changedCount > 0 ? changeId : null, changed_count: changedCount };
}

/** 바꾼 뒤의 사진. `exif_json`은 뺀다. 바뀌지 않는 값인데 5,000장이면 약 20MB다. */
const changedPhotos = async (db: D1Database, ids: string[]) => (await findPhotos(db, ids, LIST_COLUMNS)).map(toPhoto);

/**
 * `photos`의 값을 바꾸는 유일한 길. 바꾸기 전 값을 같은 트랜잭션에서 기록한 뒤, 그 기록대로 사진을 바꾼다.
 * 폰이 사진에서 계산한 선명도(`blur_score`)만 기록 없이 `POST /photos/blur`가 쓴다. 되돌릴 사용자의 변경이 아니다.
 */
export async function changePhotos(
  db: D1Database,
  action: Action,
  targets: Target[],
  confirmedCount: number | undefined,
  request?: ChangeRequest,
  kept?: string | KeptGroup[],
  check?: Guard,
) {
  const ids = targets.map(({ id }) => id);
  // 한 묶음만 보내던 요청은 그 사진이 든 묶음에서 모두를 지운다.
  const groups = typeof kept === "string" ? [{ group: null, keep: kept, ids }] : (kept ?? []);
  const keep = JSON.stringify(groups);
  await findPhotos(db, ids, "id");
  const allOf = ALL_OF[action];
  // 조건을 받을 자리가 하나라 둘을 함께 걸 수 없다. 조용히 하나를 버리지 않게 막는다.
  if (check !== undefined && allOf !== undefined) throw new Error(`${action}에는 따로 조건을 걸 수 없다`);
  const base = check ?? (allOf === undefined ? undefined : { data: JSON.stringify(ids), sql: allOf });
  const placed = placedPhotos(action, targets);
  const guard: Guard = {
    data: JSON.stringify({ placed, base: base?.data ?? null }),
    sql: (slot) => `${inLiveFolders(`${slot} -> '$.placed'`)} AND ${base === undefined ? "TRUE" : base.sql(`(${slot} ->> '$.base')`)}`,
  };
  const change = await runChange(db, ids, { confirmedCount, request, keep, guard }, (changeId, now) => [
    db
      .prepare(
        `INSERT INTO photo_changes (change_id, photo_id, action, before_json, after_json, changed_at)
         SELECT ?1, p.id, ?2, ${currentValues("t.value ->> 'after'")}, t.value ->> 'after', ?3
         FROM json_each(?4) t JOIN photos p ON p.id = t.value ->> 'id'
         WHERE ${ONLY_IF[action]} AND ${allChangeable("?5")} AND ${keepsPhoto("?5", "?6")} AND ${guardOn(guard, "?7")}`,
      )
      .bind(changeId, action, now, JSON.stringify(targets), JSON.stringify(ids), keep, guard?.data ?? null),
    db.prepare(touchFolders("after_json")).bind(changeId, now),
    db.prepare(writeValues("after_json")).bind(changeId),
  ]);
  if (change.changed_count === 0 && placed.length > 0) await explainFolderBlocked(db, action, placed);
  return { ...change, photos: await changedPhotos(db, ids) };
}

/**
 * 폴더만 지우기(`POST /folders/:id/remove`)에서 그 폴더에 바로 든 휴지통 밖의 사진을 `target` 폴더로 옮기는 문장.
 * 같은 change_id의 폴더 기록(`person_changes`)이 남았을 때만 쓴다. 기록이 사용자가 확인한 장 수를 쓰는 순간에 다시 세어 걸러서,
 * 그사이에 들어온 사진도 함께 옮기거나 아무것도 옮기지 않는다. 휴지통에 있는 사진은 그 폴더를 그대로 가리킨다.
 * 사진 id를 요청으로 받지 않아 5,000장 한도(`MAX_PHOTOS`)가 걸리지 않는다.
 */
export const movePhotosOut = (db: D1Database, changeId: string, now: string, folderId: string, target: string) => [
  db
    .prepare(
      `INSERT INTO photo_changes (change_id, photo_id, action, before_json, after_json, changed_at)
       SELECT ?1, p.id, '${FOLDER_REMOVE}', json_object('folder_id', p.folder_id), json_object('folder_id', ?4), ?2
       FROM photos p WHERE p.folder_id = ?3 AND p.deleted_at IS NULL AND EXISTS (SELECT 1 FROM person_changes WHERE change_id = ?1)`,
    )
    .bind(changeId, now, folderId, target),
  db.prepare(touchFolders("after_json")).bind(changeId, now),
  db.prepare(writeValues("after_json")).bind(changeId),
];

/**
 * 안의 것까지 휴지통으로(`POST /folders/:id/trash`)에서 이번 묶음(`trash_change_id`가 change_id인 폴더)의 휴지통 밖 사진을 휴지통에 넣는 문장.
 * 폴더에 묶음 표시를 쓴 뒤에 실행한다. 이미 휴지통에 있던 사진은 건드리지 않아 따로 30일을 센다(`ONLY_IF.trash`와 같다).
 * 같은 change_id의 폴더 기록이 남았을 때만 쓴다. 사진 id를 받지 않아 5,000장 한도가 걸리지 않는다.
 */
export const trashPhotosIn = (db: D1Database, changeId: string, now: string) => [
  db
    .prepare(
      `INSERT INTO photo_changes (change_id, photo_id, action, before_json, after_json, changed_at)
       SELECT ?1, p.id, 'trash', json_object('deleted_at', p.deleted_at), json_object('deleted_at', ?2), ?2
       FROM photos p WHERE p.folder_id IN (SELECT id FROM folders WHERE trash_change_id = ?1) AND p.deleted_at IS NULL
         AND EXISTS (SELECT 1 FROM person_changes WHERE change_id = ?1)`,
    )
    .bind(changeId, now),
  db.prepare(touchFolders("after_json")).bind(changeId, now),
  db.prepare(writeValues("after_json")).bind(changeId),
];

/**
 * 폴더 칸 복구(`POST /folders/:id/restore`)에서 그 묶음(`trashChangeId`)이 휴지통에 넣은 사진만 꺼내는 문장. 묶음 표시를 비우기 전에 실행한다.
 * 묶음보다 먼저 버린 사진과, 하나씩 꺼낸 뒤 다시 버린 사진은 묶음의 기록이 없거나 폴더가 달라 빠진다.
 * 기록의 동작은 `restore`라, 되돌리면 지금 시각으로 다시 휴지통에 든다(`undoChange`). 꺼내면 비우기 요청도 취소된다(`writeValues`).
 */
export const restorePhotosIn = (db: D1Database, changeId: string, now: string, trashChangeId: string) => [
  db
    .prepare(
      `INSERT INTO photo_changes (change_id, photo_id, action, before_json, after_json, changed_at)
       SELECT ?1, p.id, 'restore', json_object('deleted_at', p.deleted_at), json_object('deleted_at', NULL), ?2
       FROM photos p WHERE ${IN_TRASHED_FOLDER("?3")} AND EXISTS (SELECT 1 FROM person_changes WHERE change_id = ?1)`,
    )
    .bind(changeId, now, trashChangeId),
  db.prepare(touchFolders("after_json")).bind(changeId, now),
  db.prepare(writeValues("after_json")).bind(changeId),
];

/** 이 변경 뒤에 휴지통 밖에 있을 사진과 그 사진이 들 폴더. 폴더가 null이면 지금 폴더에 그대로 있다. */
type Placed = { id: string; folder_id: string | null };

/** 옮기는 사진과 복구하는 사진. 휴지통에 넣거나 다른 값만 바꾸는 사진은 폴더가 그대로라 보지 않는다. */
const placedPhotos = (action: Action, targets: Target[]): Placed[] =>
  targets.flatMap(({ id, after }) => {
    const folder = typeof after.folder_id === "string" ? after.folder_id : null;
    return action === "restore" || folder !== null ? [{ id, folder_id: folder }] : [];
  });

/** `placed`(JSON)의 사진이 모두 살아 있는 폴더에 들게 되는지. 확인한 뒤에 폴더가 지워지면 아무 데도 보이지 않는 사진이 된다. */
const inLiveFolders = (placed: string) => `NOT EXISTS (
  SELECT 1 FROM json_each(${placed}) t JOIN photos q ON q.id = t.value ->> 'id'
  WHERE ifnull(t.value ->> 'folder_id', q.folder_id) NOT IN (${LIVE_FOLDER_IDS}))`;

/**
 * 폴더 조건에 막혀 아무것도 쓰지 않았으면 알린다. 200으로 답하면 앱은 옮긴 줄 안다.
 * 옮기기는 사용자가 고른 폴더라 404, 복구는 서버가 고른 폴더라 다시 보내면 새 자리를 찾도록 409다.
 */
async function explainFolderBlocked(db: D1Database, action: Action, placed: Placed[]): Promise<void> {
  const { results } = await db
    .prepare(
      `SELECT DISTINCT ifnull(t.value ->> 'folder_id', q.folder_id) AS id FROM json_each(?) t JOIN photos q ON q.id = t.value ->> 'id'
       WHERE ifnull(t.value ->> 'folder_id', q.folder_id) NOT IN (${LIVE_FOLDER_IDS})`,
    )
    .bind(JSON.stringify(placed))
    .all<{ id: string }>();
  if (results.length === 0) return;
  const details = { folder_ids: results.map(({ id }) => id).sort() };
  throw action === "restore" ? new ApiError(409, "folder_changed", details) : new ApiError(404, "folder_not_found", details);
}

/** 기록대로 딸린 정보를 쓴다. 있던 행은 고쳐 써서 목록의 순서(rowid)가 그대로다. `claimed`의 뜻은 `touchFolders`와 같다. */
function writeAttached(table: AttachedTable, source: Source, claimed: "" | "AND c.undone_at = ?2" = ""): string[] {
  const { key, columns } = ATTACHED[table];
  const owner = ownerColumns(table);
  const ownerOf = ownerValues(table, "c.photo_id");
  const entries = `FROM photo_changes c, json_each(c.${source}, '$.${table}') a WHERE c.change_id = ?1 ${claimed}`;
  const names = [key, ...owner, ...columns];
  const values = ["a.key", ...ownerOf, ...columns.map((c) => `a.value ->> '${c}'`)];
  const update = columns.map((column) => `${column} = excluded.${column}`).join(", ");
  return [
    `${REMOVE[table]} AS r WHERE (${[key, ...owner].map((c) => `r.${c}`).join(", ")})
     IN (SELECT ${["a.key", ...ownerOf].join(", ")} ${entries} AND a.type = 'null')`,
    `INSERT INTO ${table} (${names.join(", ")}) SELECT ${values.join(", ")} ${entries} AND a.type <> 'null'
     ON CONFLICT (${table === "photo_tags" ? "photo_id, tag_id" : key}) DO ${update === "" ? "NOTHING" : `UPDATE SET ${update}`}`,
  ];
}

/** 테이블 이름을 그대로 적는다. test/safety.test.ts가 이 세 테이블 말고는 지우는 SQL이 없는지 글자로 확인한다. */
const REMOVE: Record<AttachedTable, string> = {
  memos: "DELETE FROM memos",
  links: "DELETE FROM links",
  photo_tags: "DELETE FROM photo_tags",
};

type AttachedChange = AttachedTarget & {
  /** 행의 id마다 쓸 값. null이면 없앤다. 적지 않은 컬럼은 지금 값을 둔다. 모든 대상에 똑같이 적용한다. */
  after: Record<string, AttachedRow | null>;
  /** 지금 있는 행만 바꾼다. 그 사이에 없앤 메모를 늦게 온 수정이 되살리지 않는다. */
  existingOnly?: boolean;
  confirmedCount?: number | undefined;
  request?: ChangeRequest | undefined;
  linked?: Linked | undefined;
};

type AttachedRow = Record<string, string | null>;
type AttachedResult = { change_id: string | null; changed_count: number } & Partial<Record<AttachedTable, AttachedRow[]>>;

/**
 * 사진과 하루의 메모, 링크, 사진에 붙은 태그를 바꾸는 유일한 길. 사진의 값과 같은 기록에 남겨서
 * 같은 방법으로 되돌리고 `revision`도 바뀐다.
 * 이미 그 상태인 것은 기록하지 않는다. 기록하면 되돌릴 때 원래 붙어 있던 태그까지 나중 변경과 부딪힌다.
 */
export async function changeAttached(db: D1Database, table: AttachedTable, change: AttachedChange): Promise<AttachedResult> {
  const { after, existingOnly = false, confirmedCount, request, linked } = change;
  const { columns } = ATTACHED[table];
  const ids = recordIds(change);
  const next = (column: string) =>
    `CASE WHEN json_type(a.value, '$.${column}') IS NULL THEN r.${column} ELSE a.value ->> '${column}' END`;
  const row = (value: (column: string) => string) => `json_object(${columns.map((c) => `'${c}', ${value(c)}`).join(", ")})`;
  // 메모는 글이 그대로여도 고친 시각이 바뀌므로 늘 기록한다. `findReplay`가 이 기록의 글로 같은 요청인지 확인한다.
  const changes = table === "memos" ? ["a.type <> 'null'"] : columns.map((c) => `a.type <> 'null' AND ${next(c)} IS NOT r.${c}`);
  const differs = ["(a.type = 'null') <> (r.rowid IS NULL)", ...changes];
  const required = existingOnly && table !== "photo_tags" ? { table, id: Object.keys(after)[0]! } : undefined;

  if ("photoIds" in change) await findPhotos(db, ids, "id");
  const result = await runChange(db, ids, { confirmedCount, request, required, linked }, (changeId, now) => [
    db
      .prepare(
        `INSERT INTO photo_changes (change_id, photo_id, action, before_json, after_json, changed_at)
         SELECT ?1, t.value, 'edit',
           json_object('${table}', json_group_object(a.key, json(iif(r.rowid IS NULL, 'null', ${row((c) => `r.${c}`)})))),
           json_object('${table}', json_group_object(a.key, json(iif(a.type = 'null', 'null', ${row(next)})))), ?2
         FROM json_each(?3) t JOIN json_each(?4) a
         LEFT JOIN ${table} r ON ${sameRow(table, "t.value")}
         WHERE (${differs.join(" OR ")}) AND (?5 = 0 OR r.rowid IS NOT NULL) AND ${allChangeable("?3")}
           AND ${linked?.guard ?? "TRUE"}
         GROUP BY t.value`,
      )
      .bind(changeId, now, JSON.stringify(ids), JSON.stringify(after), existingOnly ? 1 : 0),
    ...writeAttached(table, "after_json").map((sql) => db.prepare(sql).bind(changeId)),
  ]);
  return { ...result, [table]: await readAttached(db, table, ids) };
}

/** 이 사진들이나 이 날에 딸린 행 전부. 앱은 이 대상의 것을 통째로 바꿔 끼우면 된다. */
export async function readAttached(db: D1Database, table: AttachedTable, ids: string[]): Promise<AttachedRow[]> {
  const { results } = await db
    .prepare(
      `SELECT * FROM ${table} WHERE (${ownerColumns(table).join(", ")})
       IN (SELECT ${ownerValues(table, "value").join(", ")} FROM json_each(?)) ORDER BY rowid`,
    )
    .bind(JSON.stringify(ids))
    .all<AttachedRow>();
  return results;
}

/** 딸린 정보의 지금 값이 기록대로 쓴 값과 다른지. */
const attachedChangedLater = (table: AttachedTable) => {
  const { columns } = ATTACHED[table];
  const differs = ["(a.type = 'null') <> (r.rowid IS NULL)", ...columns.map((c) => `a.value ->> '${c}' IS NOT r.${c}`)];
  return `EXISTS (SELECT 1 FROM json_each(c.after_json, '$.${table}') a
    LEFT JOIN ${table} r ON ${sameRow(table, "c.photo_id")} WHERE ${differs.join(" OR ")})`;
};

/** 지운 지 30일이 지나 글을 없앤 하루 메모의 기록인지(`jobs/eraseDayMemos.ts`). 되돌리면 글 없는 메모를 만들게 된다. */
const memoErased = `${isDay("c.photo_id")} AND EXISTS (
  SELECT 1 FROM (SELECT * FROM json_each(c.before_json, '$.memos') UNION ALL SELECT * FROM json_each(c.after_json, '$.memos'))
  WHERE type <> 'null' AND json_type(value, '$.body') IS NULL)`;

/**
 * 영상을 다시 켜게 되는데 그 영상을 이미 지운 기록인지. 끈 뒤 30일이 지나 휴지통 비우기가 영상을 지우고 키를 비웠다.
 * 되돌리면 영상 없는 라이브 포토를 만들게 된다.
 */
const videoErased = `json_type(c.before_json, '$.live_video_off_at') = 'null'
  AND p.live_video_off_at IS NOT NULL AND p.live_video_key IS NULL`;

/**
 * 되돌리면 휴지통 밖의 사진이 지운 폴더에 들게 되는지. 그 사진은 어디에도 보이지 않는다.
 * 예: F에서 G로 옮긴 뒤 F를 지우고 옮기기를 되돌림. 옛 앱도 아는 "그 뒤에 바뀐 사진"으로 알린다.
 * 같은 기록이 함께 되살리는 폴더(폴더만 지우기를 되돌림)는 살아 있는 것으로 본다.
 */
const intoDeletedFolder = `ifnull((${nextValue("before_json", "p", "deleted_at")}) IS NULL
  AND (${nextValue("before_json", "p", "folder_id")}) NOT IN (${LIVE_FOLDER_IDS} UNION ${REVIVED_FOLDER_IDS}), 0)`;

/**
 * 되돌릴 수 있는지를 사진(하루 메모면 날짜)마다 알려준다. 지금 값이 기록대로 쓴 값과 다르거나 사진이 없어졌거나
 * 되돌리면 지운 폴더에 들게 되면 `changed_later`,
 * 지우는 중이면 `purging`, 되돌릴 글이 없으면 `erased`, 되살릴 영상이 없으면 `video_erased`다.
 */
const UNDO_STATUS = `
  SELECT c.photo_id, c.undone_at, (
    SELECT count(*) FROM json_each(c.after_json) a JOIN json_each(${currentValues("c.after_json")}) n USING (key)
    WHERE a.key IN (${COLUMNS.map((column) => `'${column}'`).join(", ")}) AND a.value IS NOT n.value
  ) > 0 OR ${ATTACHED_TABLES.map(attachedChangedLater).join(" OR ")} OR (p.id IS NULL AND NOT ${isDay("c.photo_id")})
    OR ${intoDeletedFolder} AS changed_later,
    p.purge_run_id IS NOT NULL AS purging, ${memoErased} AS erased, ifnull(${videoErased}, 0) AS video_erased
  FROM photo_changes c LEFT JOIN photos p ON p.id = c.photo_id
  WHERE c.change_id = ?1`;

/**
 * 지금 값이 그 변경을 한 직후와 다른 사진이 있으면 아무것도 바꾸지 않는다. 나중에 바꾼 값이 조용히 사라지지 않는다.
 * 기록이 아니라 지금 값을 비교하므로, 그사이에 바뀌었다가 같은 값으로 돌아왔으면 되돌린다.
 *
 * 여러 장이면 사용자가 확인한 장 수가 기록의 장 수와 같아야 한다.
 * 확인과 쓰기를 한 트랜잭션에 둔다. 나누면 그 사이에 들어온 수정이나 되돌리기를 덮는다.
 * 되돌려도 되면 첫 UPDATE가 기록에 이번 요청의 표시를 남기고, 뒤의 쓰기는 그 표시가 있는 기록만 따른다.
 *
 * 인물 탭의 이름 붙이기와 합치기, 임시 태그 지우기(people.ts)도 같은 change_id로 함께 되돌린다. 얼굴이 그 뒤에 다른 사람에게 갔거나
 * 되살릴 태그의 이름을 다른 태그가 쓰면 되돌리지 않는다.
 * 비슷한 사진 묶음의 풀기, 직접 묶기, 대표 바꾸기, 한 장 빼기(similar.ts)도 같은 기록이라 함께 되돌린다. 그 뒤에 묶음이 바뀌었으면 되돌리지 않는다.
 */
export async function undoChange(db: D1Database, changeId: string, confirmedCount: number | undefined) {
  const claim = crypto.randomUUID();
  const now = nowUtc();
  const person = personWrites("before_json", "AND c.undone_at = ?2");
  const claimed = (sql: string) => db.prepare(sql).bind(changeId, claim);
  type Status = {
    photo_id: string;
    undone_at: string | null;
    changed_later: 0 | 1;
    purging: 0 | 1;
    erased: 0 | 1;
    video_erased: 0 | 1;
  };
  type PersonStatus = {
    action: string;
    undone_at: string | null;
    moved: string;
    taken: string | null;
    similar_moved: string;
    folders_moved: string;
  };
  const statements = (names: string) => [
    db.prepare(UNDO_STATUS).bind(changeId),
    db.prepare(PERSON_UNDO_STATUS).bind(changeId),
    // 인물 탭의 기록(people.ts)은 사진의 기록이 하나도 없을 수 있어서 따로 표시하고, 사진의 기록은 이 표시가 있어야 따른다.
    db
      .prepare(
        `UPDATE person_changes SET undone_at = ?2
         WHERE change_id = ?1 AND ${PERSON_UNDOABLE} AND undone_at IS NULL AND NOT EXISTS (
           SELECT 1 FROM (${UNDO_STATUS}) WHERE undone_at IS NOT NULL OR changed_later OR purging OR erased OR video_erased)
           AND NOT ${PERSON_UNDO_BLOCKED}
           AND (SELECT count(*) FROM photo_changes WHERE change_id = ?1) IN (0, 1, ?3)`,
      )
      .bind(changeId, claim, confirmedCount ?? null),
    db
      .prepare(
        `UPDATE photo_changes SET undone_at = ?2
         WHERE change_id = ?1 AND NOT EXISTS (
           SELECT 1 FROM (${UNDO_STATUS}) WHERE undone_at IS NOT NULL OR changed_later OR purging OR erased OR video_erased)
           AND (SELECT count(*) FROM photo_changes WHERE change_id = ?1) IN (1, ?3)
           AND NOT EXISTS (SELECT 1 FROM person_changes WHERE change_id = ?1 AND undone_at IS NOT ?2)`,
      )
      .bind(changeId, claim, confirmedCount ?? null),
    // 합치기로 없어진 사람은 사진에 다시 붙이기 전에 되살린다.
    ...person.first.map(claimed),
    // 폴더 기록을 되돌리면 폴더를 먼저 제자리로 돌린다. 사진이 돌아갈 폴더다.
    ...folderWrites("before_json", "AND c.undone_at = ?2").map((sql) => db.prepare(sql).bind(changeId, claim, names, now)),
    db.prepare(touchFolders("before_json", "AND c.undone_at = ?3")).bind(changeId, now, claim),
    db.prepare(`${writeValues("before_json")} AND c.undone_at = ?2`).bind(changeId, claim),
    ...ATTACHED_TABLES.flatMap((table) => writeAttached(table, "before_json", "AND c.undone_at = ?2")).map(claimed),
    ...person.last.map(claimed),
    ...UNDO_SIMILAR.map(claimed),
    // 복구를 되돌리면 다시 휴지통이다. 예전 시각을 그대로 쓰면 30일이 이미 지나 바로 지워질 수 있다.
    db
      .prepare(
        `UPDATE photos SET deleted_at = ?3 WHERE deleted_at IS NOT NULL AND id IN (
           SELECT photo_id FROM photo_changes WHERE change_id = ?1 AND undone_at = ?2 AND action = 'restore')`,
      )
      .bind(changeId, claim, now),
    // 폴더 칸도 같다. 칸은 맨 위 폴더의 지운 시각으로 30일을 세어, 빈 하위 폴더만 든 칸이 일찍 빠지지 않게 지금 시각으로 맞춘다.
    db
      .prepare(
        `UPDATE folders SET deleted_at = ?3 WHERE deleted_at IS NOT NULL AND id IN (
           SELECT t.key FROM person_changes c, json_each(c.before_json, '$.folders') t
           WHERE c.change_id = ?1 AND c.undone_at = ?2 AND c.action = '${FOLDER_RESTORE}')`,
      )
      .bind(changeId, claim, now),
    // 다시 켜기를 되돌리면 다시 끈 것이다. 복구처럼 예전 시각을 쓰면 30일이 이미 지나 영상이 바로 지워질 수 있다.
    db
      .prepare(
        `UPDATE photos SET live_video_off_at = ?3 WHERE live_video_off_at IS NOT NULL AND id IN (
           SELECT photo_id FROM photo_changes WHERE change_id = ?1 AND undone_at = ?2 AND action = 'live_on')`,
      )
      .bind(changeId, claim, now),
    db.prepare("UPDATE photo_changes SET undone_at = ?3 WHERE change_id = ?1 AND undone_at = ?2").bind(changeId, claim, now),
    db.prepare("UPDATE person_changes SET undone_at = ?3 WHERE change_id = ?1 AND undone_at = ?2").bind(changeId, claim, now),
  ];
  // 되살릴 폴더의 이름을 정한 뒤 쓰기 전에 같은 자리에 같은 이름이 생기면 트랜잭션 전체가 막힌다. 이름을 다시 정해 한 번 더 한다.
  const run = async (tries: number): Promise<D1Result<Status | PersonStatus>[]> => {
    try {
      return await db.batch<Status | PersonStatus>(statements(await revivedNames(db, changeId)));
    } catch (error) {
      if (!isNameConflict(error)) throw error;
      if (tries >= 2) throw new ApiError(409, "write_conflict");
      return run(tries + 1);
    }
  };
  const [status, personStatus] = await run(0);

  const rows = status!.results as Status[];
  const personRow = personStatus!.results[0] as PersonStatus | undefined;
  if (rows.length === 0 && personRow === undefined) throw new ApiError(404, "change_not_found", { change_id: changeId });
  if (rows.some(({ undone_at }) => undone_at !== null) || (personRow?.undone_at ?? null) !== null) {
    throw new ApiError(409, "already_undone");
  }
  const erased = rows.filter((row) => row.erased === 1).map(({ photo_id }) => photo_id);
  if (erased.length > 0) throw new ApiError(409, "memo_erased", describeTargets(erased));
  // 다른 사람에게 간 얼굴의 사진도 그 뒤에 바뀐 사진으로 알린다. 되돌리면 그 사람의 얼굴을 가져오게 된다.
  // 비슷한 사진 묶음도 그 뒤에 바뀐 묶음의 사진을 알린다.
  const movedElsewhere: string[] = personRow === undefined ? [] : [...JSON.parse(personRow.moved), ...JSON.parse(personRow.similar_moved)];
  const changedLater = [
    ...new Set([...rows.filter(({ changed_later }) => changed_later === 1).map(({ photo_id }) => photo_id), ...movedElsewhere]),
  ];
  // 그 뒤에 이름이나 자리가 바뀐 폴더, 되살릴 자리가 없어진 위 폴더. 옛 앱은 모르는 칸이라 사진 목록과 함께 준다.
  const foldersMoved: string[] = personRow === undefined ? [] : (JSON.parse(personRow.folders_moved) as string[]).sort();
  if (foldersMoved.length > 0) {
    throw new ApiError(409, "changed_later", { ...describeTargets(changedLater.sort()), folder_ids: foldersMoved });
  }
  if (changedLater.length > 0) throw new ApiError(409, "changed_later", describeTargets(changedLater.sort()));
  const purging = rows.filter((row) => row.purging === 1).map(({ photo_id }) => photo_id);
  if (purging.length > 0) throw new ApiError(409, "photo_purging", { photo_ids: purging });
  const videoGone = rows.filter((row) => row.video_erased === 1).map(({ photo_id }) => photo_id);
  if (videoGone.length > 0) throw new ApiError(409, "live_video_erased", { photo_ids: videoGone });
  if (rows.length > 1 && confirmedCount !== rows.length) {
    throw new ApiError(409, "confirmation_required", { target_count: rows.length });
  }
  if (personRow?.taken != null) throw new ApiError(409, "tag_name_taken", { tag: JSON.parse(personRow.taken) });

  const ids = rows.map(({ photo_id }) => photo_id);
  const { results: changed } = await db
    .prepare("SELECT DISTINCT a.key FROM photo_changes c, json_each(c.after_json) a WHERE c.change_id = ?")
    .bind(changeId)
    .all<{ key: string }>();
  const attached = ATTACHED_TABLES.filter((table) => changed.some(({ key }) => key === table));
  // 폴더째 옮기거나 버린 사진은 수만 장일 수 있다. 목록 한 장보다 많으면 사진을 넣지 않고, 앱이 `/sync`로 맞춘다.
  const omitted = FOLDER_UNDOABLE.includes(personRow?.action ?? "") && rows.length > PAGE_SIZE;
  return {
    change_id: changeId,
    changed_count: rows.length,
    photos: omitted ? [] : await changedPhotos(db, describeTargets(ids).photo_ids),
    ...Object.fromEntries(await Promise.all(attached.map(async (table) => [table, await readAttached(db, table, ids)] as const))),
  };
}

/**
 * 앱이 다시 만든 JSON은 순서가 다를 수 있다. 키는 스키마를 거치면서 같은 순서가 되고, 배열은 여기서 맞춘다.
 * 변경 요청의 배열(사진, 태그)은 모두 순서에 뜻이 없다.
 */
const canonical = (body: unknown) =>
  JSON.stringify(body, (_, value) => (Array.isArray(value) ? value.map((item) => JSON.stringify(item)).sort() : value));

async function sha256(text: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
}

/** 앱이 정한 id로 온 요청. 같은 주소에 같은 내용이면 `fingerprint`가 같다. */
export async function changeRequest({ method, path }: { method: string; path: string }, id: string, content: unknown) {
  return { id, fingerprint: await sha256(`${method} ${path} ${canonical(content)}`) };
}

/** 응답에 넣을 종류와 그 사진이나 날짜. 메모나 링크의 id로 온 요청은 주인을 모르므로, 처음 요청이 남긴 것을 쓴다. */
type Reply = { table: "photos" | AttachedTable } & (AttachedTarget | { photoIds?: never });

/**
 * 변경 요청을 실행한다. 앱이 정한 `change_id`로 이미 끝난 요청이면 다시 바꾸지 않고, 그때의 결과와 지금 값을 준다.
 * `run`에는 사진, 폴더, 태그가 있는지 보는 것까지 넣는다. 밖에 두면 같은 요청이 그 사이에 바꾼 것을 보고 "없다"고 답할 수 있다.
 */
export async function changeOnce<T>(
  db: D1Database,
  { method, path }: { method: string; path: string },
  { change_id, ...body }: { change_id?: string | undefined } & Record<string, unknown>,
  reply: Reply,
  run: (request: ChangeRequest | undefined) => Promise<T>,
) {
  if (change_id === undefined) return run(undefined);
  // 짧은 글은 해시로도 맞혀 볼 수 있다. 사진을 완전히 지운 뒤에 남지 않게 메모 글은 빼고, 변경 기록의 글과 직접 비교한다.
  const memoBody = reply.table === "memos" ? (body.body as string | undefined) : undefined;
  const content = reply.table === "memos" ? { ...body, body: undefined } : body;
  const request = await changeRequest({ method, path }, change_id, content);

  const replay = await findReplay(db, request, memoBody, reply);
  if (replay !== null) return replay;
  try {
    return await run(request);
  } catch (error) {
    // 같은 id의 다른 요청이 먼저 끝났거나, 저장한 뒤에 실패했을 수 있다.
    const finished = await findReplay(db, request, memoBody, reply);
    if (finished !== null) return finished;
    throw error;
  }
}

/** 이 id로 끝난 요청이 없으면 null. 내용이 다르면 거절한다. 읽기만 한다. */
async function findReplay(db: D1Database, request: ChangeRequest, memoBody: string | undefined, { table, ...target }: Reply) {
  type Found = { request_json: string | null; changed_count: number; undone: 0 | 1; memo_body: string | null };
  const found = (await db
    .prepare(
      `SELECT (SELECT after_json FROM photo_changes WHERE change_id = ${REQUEST}) AS request_json,
         count(*) AS changed_count, count(undone_at) > 0 AS undone,
         (SELECT a.value ->> 'body' FROM photo_changes c, json_each(c.after_json, '$.memos') a WHERE c.change_id = ?1) AS memo_body
       FROM photo_changes WHERE change_id = ?1`,
    )
    .bind(request.id)
    .first<Found>())!;
  const reused = new ApiError(409, "change_id_reused", { change_id: request.id });
  if (found.request_json === null) {
    // 앱이 보낸 id가 아니라 서버가 만든 id다.
    if (found.changed_count > 0) throw reused;
    return null;
  }
  const first = JSON.parse(found.request_json) as { fingerprint: string; photo_id: string };
  // 사진을 완전히 지웠거나 하루 메모를 지운 지 30일이 지났으면 기록의 글도 없어서 비교할 수 없다.
  const sameMemo = memoBody === undefined || found.memo_body === null || found.memo_body === memoBody;
  if (first.fingerprint !== request.fingerprint || !sameMemo) throw reused;

  const ids = "day" in target || target.photoIds !== undefined ? recordIds(target) : [first.photo_id];
  return {
    change_id: found.changed_count > 0 ? request.id : null,
    changed_count: found.changed_count,
    replayed: true,
    undone: found.undone === 1,
    [table]: table === "photos" ? (await findRemainingPhotos(db, ids, LIST_COLUMNS)).map(toPhoto) : await readAttached(db, table, ids),
  };
}

import { ApiError } from "./errors.ts";
import { findPhotos, toPhoto } from "./photo.ts";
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
  "deleted_at",
] as const;

type Action = "edit" | "trash" | "restore";
type Target = { id: string; after: Record<string, string | number | null> };

/** 이미 그 상태인 사진은 건너뛴다. 다시 휴지통에 넣어도 30일을 처음부터 세지 않는다. */
const ONLY_IF: Record<Action, string> = {
  edit: "TRUE",
  trash: "p.deleted_at IS NULL",
  restore: "p.deleted_at IS NOT NULL",
};

/** `keys`(JSON 객체)에 있는 컬럼만 골라, 사진의 지금 값으로 JSON을 만든다. */
const currentValues = (keys: string) => `(
  SELECT json_group_object(key, CASE key ${COLUMNS.map((c) => `WHEN '${c}' THEN p.${c}`).join(" ")} END)
  FROM json_each(${keys})
)`;

type Source = "before_json" | "after_json";

/** 기록대로 쓴 뒤의 값. 기록의 JSON에 없는 컬럼은 지금 값이다. 키가 없는 것과 값이 null인 것은 다르다. */
const nextValue = (source: Source, photo: string, column: (typeof COLUMNS)[number]) =>
  `CASE WHEN json_type(c.${source}, '$.${column}') IS NULL THEN ${photo}.${column}
    ELSE json_extract(c.${source}, '$.${column}') END`;

/** 휴지통에서 나오면 "지금 비우기" 요청도 취소한다. 다시 버렸을 때 30일을 새로 센다. */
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

/**
 * 사진을 바꾸는 유일한 길. 바꾸기 전 값을 같은 트랜잭션에서 기록한 뒤, 그 기록대로 사진을 바꾼다.
 * 여러 장이면 사용자가 확인한 장 수가 실제 대상 수와 같아야 실행한다(AGENTS.md 0-6).
 * 지우는 중인 사진이 섞여 있으면 아무것도 바꾸지 않는다. 확인과 쓰기가 한 트랜잭션이라 그 사이에 지우기가 시작될 수 없다.
 */
export async function changePhotos(
  db: D1Database,
  action: Action,
  targets: Target[],
  confirmedCount: number | undefined,
) {
  const ids = targets.map(({ id }) => id);
  await findPhotos(db, ids);
  if (targets.length > 1 && confirmedCount !== targets.length) {
    throw new ApiError(409, "confirmation_required", { target_count: targets.length });
  }

  const changeId = crypto.randomUUID();
  const now = nowUtc();
  const [purging, recorded] = await db.batch<{ id: string }>([
    db
      .prepare("SELECT id FROM photos WHERE purge_run_id IS NOT NULL AND id IN (SELECT value FROM json_each(?))")
      .bind(JSON.stringify(ids)),
    db
      .prepare(
        `INSERT INTO photo_changes (change_id, photo_id, action, before_json, after_json, changed_at)
         SELECT ?1, p.id, ?2, ${currentValues("t.value ->> 'after'")}, t.value ->> 'after', ?3
         FROM json_each(?4) t JOIN photos p ON p.id = t.value ->> 'id'
         WHERE ${ONLY_IF[action]}
           -- 위의 확인 뒤에 없어진 사진이 있으면 나머지도 바꾸지 않는다.
           AND NOT EXISTS (SELECT 1 FROM json_each(?4) m WHERE m.value ->> 'id' NOT IN (SELECT id FROM photos))
           AND NOT EXISTS (
             SELECT 1 FROM json_each(?4) m JOIN photos q ON q.id = m.value ->> 'id' WHERE q.purge_run_id IS NOT NULL)`,
      )
      .bind(changeId, action, now, JSON.stringify(targets)),
    db.prepare(touchFolders("after_json")).bind(changeId, now),
    db.prepare(writeValues("after_json")).bind(changeId),
  ]);

  if (purging!.results.length > 0) {
    throw new ApiError(409, "photo_purging", { photo_ids: purging!.results.map(({ id }) => id) });
  }
  return {
    change_id: recorded!.meta.changes > 0 ? changeId : null,
    changed_count: recorded!.meta.changes,
    photos: (await findPhotos(db, ids)).map(toPhoto),
  };
}

/** 되돌릴 수 있는지를 사진마다 알려준다. 그 뒤에 같은 값을 또 바꿨거나 사진이 없어졌으면 `changed_later`, 지우는 중이면 `purging`이다. */
const UNDO_STATUS = `
  SELECT c.photo_id, c.undone_at, (
    SELECT count(*) FROM json_each(c.after_json) a JOIN json_each(${currentValues("c.after_json")}) n USING (key)
    WHERE a.value IS NOT n.value
  ) > 0 OR p.id IS NULL AS changed_later, p.purge_run_id IS NOT NULL AS purging
  FROM photo_changes c LEFT JOIN photos p ON p.id = c.photo_id
  WHERE c.change_id = ?1`;

/**
 * 그 뒤에 같은 값을 또 바꾼 사진이 있으면 아무것도 바꾸지 않는다. 나중에 한 수정이 조용히 사라지지 않는다.
 *
 * 여러 장이면 사용자가 확인한 장 수가 기록의 장 수와 같아야 한다.
 * 확인과 쓰기를 한 트랜잭션에 둔다. 나누면 그 사이에 들어온 수정이나 되돌리기를 덮는다.
 * 되돌려도 되면 첫 UPDATE가 기록에 이번 요청의 표시를 남기고, 뒤의 쓰기는 그 표시가 있는 기록만 따른다.
 */
export async function undoChange(db: D1Database, changeId: string, confirmedCount: number | undefined) {
  const claim = crypto.randomUUID();
  const now = nowUtc();
  type Status = { photo_id: string; undone_at: string | null; changed_later: 0 | 1; purging: 0 | 1 };
  const [status] = await db.batch<Status>([
    db.prepare(UNDO_STATUS).bind(changeId),
    db
      .prepare(
        `UPDATE photo_changes SET undone_at = ?2
         WHERE change_id = ?1 AND NOT EXISTS (
           SELECT 1 FROM (${UNDO_STATUS}) WHERE undone_at IS NOT NULL OR changed_later OR purging)
           AND (SELECT count(*) FROM photo_changes WHERE change_id = ?1) IN (1, ?3)`,
      )
      .bind(changeId, claim, confirmedCount ?? null),
    db.prepare(touchFolders("before_json", "AND c.undone_at = ?3")).bind(changeId, now, claim),
    db.prepare(`${writeValues("before_json")} AND c.undone_at = ?2`).bind(changeId, claim),
    // 복구를 되돌리면 다시 휴지통이다. 예전 시각을 그대로 쓰면 30일이 이미 지나 바로 지워질 수 있다.
    db
      .prepare(
        `UPDATE photos SET deleted_at = ?3 WHERE deleted_at IS NOT NULL AND id IN (
           SELECT photo_id FROM photo_changes WHERE change_id = ?1 AND undone_at = ?2 AND action = 'restore')`,
      )
      .bind(changeId, claim, now),
    db.prepare("UPDATE photo_changes SET undone_at = ?3 WHERE change_id = ?1 AND undone_at = ?2").bind(changeId, claim, now),
  ]);

  const rows = status!.results;
  if (rows.length === 0) throw new ApiError(404, "change_not_found", { change_id: changeId });
  if (rows.some(({ undone_at }) => undone_at !== null)) throw new ApiError(409, "already_undone");
  const changedLater = rows.filter(({ changed_later }) => changed_later === 1).map(({ photo_id }) => photo_id);
  if (changedLater.length > 0) throw new ApiError(409, "changed_later", { photo_ids: changedLater });
  const purging = rows.filter((row) => row.purging === 1).map(({ photo_id }) => photo_id);
  if (purging.length > 0) throw new ApiError(409, "photo_purging", { photo_ids: purging });
  if (rows.length > 1 && confirmedCount !== rows.length) {
    throw new ApiError(409, "confirmation_required", { target_count: rows.length });
  }

  return {
    change_id: changeId,
    changed_count: rows.length,
    photos: (await findPhotos(db, rows.map(({ photo_id }) => photo_id))).map(toPhoto),
  };
}

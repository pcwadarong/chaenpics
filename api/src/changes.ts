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

/** 기록의 JSON에 있는 컬럼만 사진에 쓴다. 키가 없는 것과 값이 null인 것은 다르다. */
const writeValues = (source: "before_json" | "after_json") => `
  UPDATE photos SET ${COLUMNS.map(
    (c) => `${c} = CASE WHEN json_type(c.${source}, '$.${c}') IS NULL THEN photos.${c}
      ELSE json_extract(c.${source}, '$.${c}') END`,
  ).join(", ")}
  FROM photo_changes c
  WHERE c.change_id = ?1 AND c.photo_id = photos.id`;

/**
 * 사진을 바꾸는 유일한 길. 바꾸기 전 값을 같은 트랜잭션에서 기록한 뒤, 그 기록대로 사진을 바꾼다.
 * 여러 장이면 사용자가 확인한 장 수가 실제 대상 수와 같아야 실행한다(AGENTS.md 0-6).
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
  const [recorded] = await db.batch([
    db
      .prepare(
        `INSERT INTO photo_changes (change_id, photo_id, action, before_json, after_json, changed_at)
         SELECT ?1, p.id, ?2, ${currentValues("t.value ->> 'after'")}, t.value ->> 'after', ?3
         FROM json_each(?4) t JOIN photos p ON p.id = t.value ->> 'id'
         WHERE ${ONLY_IF[action]}`,
      )
      .bind(changeId, action, nowUtc(), JSON.stringify(targets)),
    db.prepare(writeValues("after_json")).bind(changeId),
  ]);

  return {
    change_id: recorded!.meta.changes > 0 ? changeId : null,
    changed_count: recorded!.meta.changes,
    photos: (await findPhotos(db, ids)).map(toPhoto),
  };
}

/** 그 뒤에 같은 값을 또 바꾼 사진이 있으면 아무것도 바꾸지 않는다. 나중에 한 수정이 조용히 사라지지 않는다. */
export async function undoChange(db: D1Database, changeId: string) {
  const { results } = await db
    .prepare(
      `SELECT c.photo_id, c.undone_at, (
         SELECT count(*) FROM json_each(c.after_json) a JOIN json_each(${currentValues("c.after_json")}) n USING (key)
         WHERE a.value IS NOT n.value
       ) > 0 OR p.id IS NULL AS changed_later
       FROM photo_changes c LEFT JOIN photos p ON p.id = c.photo_id
       WHERE c.change_id = ?`,
    )
    .bind(changeId)
    .all<{ photo_id: string; undone_at: string | null; changed_later: 0 | 1 }>();

  if (results.length === 0) throw new ApiError(404, "change_not_found", { change_id: changeId });
  if (results.some(({ undone_at }) => undone_at !== null)) throw new ApiError(409, "already_undone");
  const changedLater = results.filter(({ changed_later }) => changed_later === 1).map(({ photo_id }) => photo_id);
  if (changedLater.length > 0) throw new ApiError(409, "changed_later", { photo_ids: changedLater });

  const now = nowUtc();
  await db.batch([
    db.prepare(writeValues("before_json")).bind(changeId),
    // 복구를 되돌리면 다시 휴지통이다. 예전 시각을 그대로 쓰면 30일이 이미 지나 바로 지워질 수 있다.
    db
      .prepare(
        `UPDATE photos SET deleted_at = ?2 WHERE deleted_at IS NOT NULL AND id IN (
           SELECT photo_id FROM photo_changes WHERE change_id = ?1 AND action = 'restore')`,
      )
      .bind(changeId, now),
    db.prepare("UPDATE photo_changes SET undone_at = ?2 WHERE change_id = ?1").bind(changeId, now),
  ]);

  return {
    change_id: changeId,
    changed_count: results.length,
    photos: (await findPhotos(db, results.map(({ photo_id }) => photo_id))).map(toPhoto),
  };
}

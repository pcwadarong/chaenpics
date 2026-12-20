import { isDay } from "../changes.ts";
import { toUtcSeconds } from "../validate.ts";

const KEEP_SECONDS = 30 * 24 * 60 * 60;

/** 변경 기록에서 그 메모의 글이 있는 자리. 같은 기록에 다른 메모가 있어도 건드리지 않는다. */
const BODY = `'$.memos."' || m.memo_id || '".body'`;

/**
 * 지운 지 30일이 넘은 하루 메모의 글을 변경 기록에서 없앤다. 정확히 30일이면 아직 없애지 않는다.
 * 줄과 메모의 id, 시각은 남아서, 되돌리려 하면 `undoChange`가 `memo_erased`로 거절한다.
 *
 * 지금 없는 메모만 본다. 지웠다가 되돌린 메모는 있는 메모라서 예전 기록도 그대로다.
 * 지운 시각은 그 메모의 기록 중 가장 나중 시각이다. 추가를 되돌려서 없어졌으면 `undone_at`이 그 시각이다.
 * 없어진 메모는 다시 지우거나 고칠 수 없어서 그 뒤의 기록이 생기지 않는다.
 *
 * 고르기와 없애기가 한 문장이라, 그 사이에 되돌린 메모의 글을 없애거나 일부만 없앤 채로 끝나지 않는다.
 * 이미 없앤 줄은 다시 쓰지 않으므로 몇 번을 실행해도 된다.
 */
export async function eraseDayMemos(db: D1Database, { clock = Date.now }: { clock?: () => number } = {}): Promise<number> {
  const { meta } = await db
    .prepare(
      `UPDATE photo_changes SET before_json = json_remove(before_json, ${BODY}), after_json = json_remove(after_json, ${BODY})
       FROM (
         SELECT c.photo_id AS target, a.key AS memo_id
         FROM photo_changes c, json_each(c.after_json, '$.memos') a
         WHERE ${isDay("c.photo_id")}
         GROUP BY c.photo_id, a.key
         HAVING max(max(c.changed_at, ifnull(c.undone_at, ''))) < ?1 AND a.key NOT IN (SELECT id FROM memos)
       ) m
       WHERE photo_changes.photo_id = m.target
         AND (json_type(before_json, ${BODY}) IS NOT NULL OR json_type(after_json, ${BODY}) IS NOT NULL)`,
    )
    .bind(toUtcSeconds(clock() - KEEP_SECONDS * 1000))
    .run();
  return meta.changes;
}

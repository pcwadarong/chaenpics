/**
 * 비슷한 사진 묶음을 쓰고 되돌리는 SQL(routes/similar.ts). 기록은 인물 탭과 같은 `person_changes`에 남겨 `revision`이 바뀐다.
 *
 * 기록의 모양은 `people.ts`처럼 테이블 이름 아래에 행의 id마다 값을 담고, 없는 행은 null이다.
 * - `similar_groups`: `{"group-a": {"stacked": 1, "cover_photo_id": "photo-01", "origin": "auto"}}`
 * - `similar_members`: `{"photo-01": {"group_id": "group-a", "distance": 0, "keep": 1}}`. 한 사진은 한 묶음에만 있어서 사진 id가 키다
 *
 * 사용자가 바꾼 기록(`USER_ACTIONS`)은 바뀌는 묶음과 그 구성원을 빠짐없이 담는다(`closed`). 되돌릴 때는 그 행을 모두 지우고 `before_json`대로 다시 쓴다.
 * 폰이 계산해 올린 기록(`similar_detect`)은 되돌리지 않는다. `before_json`은 지운 자동 묶음, `after_json`은 새로 만든 묶음이다.
 */

/** 사용자가 바꾼 기록. `POST /changes/:id/undo`로 되돌린다(people.ts의 `UNDOABLE`). */
export const USER_ACTIONS = ["similar_edit", "similar_manual", "similar_remove"] as const;

export type Keys = { groups: string[]; photos: string[] };

/** 테이블 이름을 그대로 적는다. test/safety.test.ts가 이 두 테이블 말고는 지우는 SQL이 없는지 글자로 확인한다. */
const REMOVE = {
  members: "DELETE FROM similar_members",
  groups: "DELETE FROM similar_groups",
};

const groupRow = (id: string) =>
  `(SELECT json_object('stacked', stacked, 'cover_photo_id', cover_photo_id, 'origin', origin) FROM similar_groups WHERE id = ${id})`;
const memberRow = (photo: string) =>
  `(SELECT json_object('group_id', group_id, 'distance', distance, 'keep', keep) FROM similar_members WHERE photo_id = ${photo}
    ORDER BY group_id LIMIT 1)`;

/** id 목록(`value` 한 칸)의 지금 값. 없는 행은 null이다. */
const groupsNow = (ids: string) => `(SELECT json_group_object(value, json(${groupRow("value")})) FROM (${ids}))`;
const membersNow = (ids: string) => `(SELECT json_group_object(value, json(${memberRow("value")})) FROM (${ids}))`;

/** 요청이 가리키는 키(JSON `{groups, photos}`). */
const keyed = (keys: string, part: keyof Keys) => `SELECT value FROM json_each(${keys}, '$.${part}')`;

/**
 * 문장이 쓰는 만큼만 값을 넣는다. D1은 문장의 가장 큰 `?N`과 넣은 값의 수가 다르면 거절해서, 같은 값들을 여러 문장에 나눠 쓸 때 필요하다.
 */
export function bindUsed(db: D1Database, sql: string, params: (string | number | null)[]) {
  const used = Math.max(0, ...[...sql.matchAll(/\?(\d+)/g)].map(([, n]) => Number(n)));
  return db.prepare(sql).bind(...params.slice(0, used));
}

/** 이번 기록이 남았는지. 남지 않았으면 아래 쓰기는 모두 아무것도 하지 않는다. */
export const RECORDED = "EXISTS (SELECT 1 FROM person_changes WHERE change_id = ?1)";

/** 이번 기록이 다루는 묶음. 새로 만든 묶음도 들어 있다. */
const RECORD_GROUPS = "SELECT g.key FROM person_changes c, json_each(c.after_json, '$.similar_groups') g WHERE c.change_id = ?1";

/**
 * 키에 든 묶음과 사진이 서로 빠짐없는지. 키에 든 묶음의 구성원은 모두 키에 든 사진이고, 키에 든 사진이 있는 묶음은 모두 키에 든 묶음이어야 한다.
 * 그래야 되돌릴 때 이 행들만 지우고 다시 써도 다른 묶음이 망가지지 않는다. 읽은 뒤 쓰기 전에 바뀌었으면 기록을 남기지 않고 다시 읽는다.
 */
const closed = (keys: string) => `NOT EXISTS (SELECT 1 FROM similar_members m
  WHERE (m.group_id IN (${keyed(keys, "groups")}) OR m.photo_id IN (${keyed(keys, "photos")}))
    AND NOT (m.group_id IN (${keyed(keys, "groups")}) AND m.photo_id IN (${keyed(keys, "photos")})))`;

/**
 * 사용자가 바꾼 기록을 남긴다. `?1` change_id, `?2` 키, `?3` 종류, `?4` 시각, `?5` 요청의 사진(JSON 배열)이고 `valid`는 `?6`부터 쓴다.
 * `after_json`은 같은 키로 시작해 쓰기가 끝나면 `RECORD_AFTER`가 채운다. `extra`는 기록에 더 남길 값(`?7` 아래)이다.
 * `allChangeable`과 `UNUSED_ID`는 people.ts와 changes.ts의 것을 부르는 쪽이 넣는다.
 */
export const recordUserChange = (guards: string, valid: string) => `
  INSERT INTO person_changes (change_id, action, before_json, after_json, changed_at)
  SELECT ?1, ?3, s, s, ?4 FROM (SELECT json_object(
    'similar_groups', json(${groupsNow(keyed("?2", "groups"))}),
    'similar_members', json(${membersNow(keyed("?2", "photos"))})) AS s)
  WHERE ${guards} AND ${closed("?2")} AND ${valid}`;

/** 쓰기가 끝난 뒤의 값을 기록한다. 사용자의 기록은 키가 그대로이고, 자동 묶음은 새 묶음의 구성원이 더해진다. */
export const RECORD_AFTER = `UPDATE person_changes SET after_json = json_set(after_json,
    '$.similar_groups', json(${groupsNow("SELECT g.key AS value FROM json_each(person_changes.after_json, '$.similar_groups') g")}),
    '$.similar_members', json(${membersNow(`SELECT m.key AS value FROM json_each(person_changes.after_json, '$.similar_members') m
      UNION SELECT photo_id FROM similar_members WHERE group_id IN (
        SELECT g.key FROM json_each(person_changes.after_json, '$.similar_groups') g)`)}))
  WHERE change_id = ?1`;

/**
 * 묶음을 바꾼 뒤 지킬 것을 맞춘다. 이번 기록이 다룬 묶음만 본다.
 * 1. 한 장 이하만 남은 묶음은 없앤다. 한 장짜리 묶음은 그리드에서 보통 사진과 같고, 그 사진을 다른 묶음에 넣지 못하게 막기만 한다.
 * 2. 대표 사진이 구성원이 아니면 남은 사진에서 고른다. 휴지통에 없는 것, 남기기로 한 것, 가장 비슷한 것 순이다(jobs/purgeTrash.ts와 같다).
 * 3. 남길 사진이 없으면 대표 사진을 남긴다.
 */
export const FIX_GROUPS = [
  `${REMOVE.members} WHERE group_id IN (${RECORD_GROUPS})
     AND (SELECT count(*) FROM similar_members x WHERE x.group_id = similar_members.group_id) < 2`,
  `${REMOVE.groups} WHERE id IN (${RECORD_GROUPS}) AND NOT EXISTS (SELECT 1 FROM similar_members m WHERE m.group_id = similar_groups.id)`,
  `UPDATE similar_groups SET cover_photo_id = (
     SELECT m.photo_id FROM similar_members m JOIN photos p ON p.id = m.photo_id WHERE m.group_id = similar_groups.id
     ORDER BY p.deleted_at IS NOT NULL, m.keep DESC, m.distance, m.photo_id LIMIT 1)
   WHERE id IN (${RECORD_GROUPS})
     AND NOT EXISTS (SELECT 1 FROM similar_members m WHERE m.group_id = similar_groups.id AND m.photo_id = similar_groups.cover_photo_id)`,
  `UPDATE similar_members SET keep = 1 WHERE group_id IN (${RECORD_GROUPS})
     AND photo_id = (SELECT cover_photo_id FROM similar_groups g WHERE g.id = similar_members.group_id)
     AND NOT EXISTS (SELECT 1 FROM similar_members k WHERE k.group_id = similar_members.group_id AND k.keep = 1)`,
];

/** 묶음에서 사진을 뺀다. `?2`는 사진 id의 JSON 배열이다. 남은 묶음은 `FIX_GROUPS`가 맞춘다. */
export const DETACH_PHOTOS = `${REMOVE.members} WHERE photo_id IN (SELECT value FROM json_each(?2)) AND ${RECORDED}`;

/**
 * 다시 추천 안 함으로 한 묶음 중 그 뒤에 가져온 사진과 새로 묶인 것. 새 묶음(`?2`) 하나가 아래 둘을 모두 채워야 한다.
 * 1. 그 묶음의 휴지통 밖 구성원이 모두 들어 있다. 묶음이 갈리면 숨긴 채 그대로 둔다. 조각이 요청 둘에 걸쳐 앞 요청이 묶음을 지우고
 *    뒤 요청이 오지 않으면 남은 사진이 어느 묶음에도 없게 되고, 새 사진 없는 조각이 숨김에서 풀리기도 해서다.
 * 2. 다시 추천 안 함으로 한 때보다 늦게 가져왔고 휴지통에 없으며, 이번 요청으로 그대로 남는 묶음에 있지 않은 사진이 있다.
 *    그대로 남는 묶음은 사용자가 만들거나 손댄 묶음(`manual`)과 다시 추천 안 함으로 한 묶음이다. 그 사진은 새 묶음에 들어가지 못해서
 *    세면 새 사진 없이 숨긴 묶음만 새 id로 풀린다. 다시 추천 안 함 묶음의 사진은 그 묶음이 바뀌든 아니든 세지 않아서 순환 없이 정해진다.
 *    숨긴 묶음 여럿이 한 새 묶음에 모두 들어가면 그 새 묶음에 이 사진이 있을 때 함께 바뀐다. 이번 요청이 바꾸는 자동 묶음의 사진은 센다.
 * 기준값이나 계산이 바뀌어 묶음만 달라졌거나 복구한 옛 사진이 들어오면 가져온 때가 그 전이라 아니다.
 * 요청의 사진마다 색인으로 묶음과 다시 추천 안 함 줄을 한 번씩 찾고, 걸린 새 묶음의 사진과 그 묶음의 구성원만 읽는다.
 * 상관 없는 부분 질의라 문장마다 한 번만 돈다. 다시 추천 안 함 묶음마다 요청을 훑으면 그 묶음 수만큼 요청을 다시 읽는다
 * (묶음 999개면 읽은 행이 108만에서 2,508만이 된다).
 */
const RESURFACED = `SELECT x.group_id FROM json_each(?2) n
  CROSS JOIN json_each(n.value, '$.members') a
  CROSS JOIN similar_members x ON x.photo_id = a.value ->> 'photo_id'
  CROSS JOIN dismissed_suggestions d ON d.kind = 'similar_group' AND d.target_id = x.group_id
  WHERE NOT EXISTS (SELECT 1 FROM similar_members y JOIN photos q ON q.id = y.photo_id
      WHERE y.group_id = x.group_id AND q.deleted_at IS NULL
        AND NOT EXISTS (SELECT 1 FROM json_each(n.value, '$.members') c WHERE c.value ->> 'photo_id' = y.photo_id))
    AND EXISTS (SELECT 1 FROM json_each(n.value, '$.members') b CROSS JOIN photos p ON p.id = b.value ->> 'photo_id'
      WHERE p.imported_at > d.dismissed_at AND p.deleted_at IS NULL
        AND NOT EXISTS (SELECT 1 FROM similar_members z CROSS JOIN similar_groups k ON k.id = z.group_id
          WHERE z.photo_id = p.id AND (k.origin <> 'auto'
            OR EXISTS (SELECT 1 FROM dismissed_suggestions e WHERE e.kind = 'similar_group' AND e.target_id = k.id))))`;

/**
 * 폰이 다시 계산하면 지우는 자동 묶음. `?3`(계산한 사진의 JSON 배열) 중 한 장이라도 들어 있는 묶음이다.
 * 사용자가 만들거나 손댄 묶음(`manual`)은 지우지 않는다. 정리 화면에서 다시 추천 안 함으로 한 묶음도 지우지 않지만,
 * 그 뒤에 가져온 사진과 새로 묶였으면(`RESURFACED`) 지우고 새 묶음으로 바꾼다. 새 묶음은 새 id라 다시 추천 안 함이 따라가지 않아 정리 화면에 다시 보인다.
 * 지우지 않는 묶음의 사진은 새 묶음에도 넣지 않는다.
 * 요청의 사진마다 `similar_members_photo_id` 색인으로 묶음을 찾는다(`CROSS JOIN`이 순서를 묶는다). 묶음마다 요청의 사진 목록을 훑으면
 * 읽은 행이 "묶음의 구성원 수 × 요청의 사진 수"가 된다(묶음 1,600개에 2,000장이면 608만 행).
 */
const REPLACEABLE = `SELECT DISTINCT g.id AS value FROM json_each(?3) j
  CROSS JOIN similar_members m ON m.photo_id = j.value
  CROSS JOIN similar_groups g ON g.id = m.group_id
  WHERE g.origin = 'auto'
    AND (NOT EXISTS (SELECT 1 FROM dismissed_suggestions d WHERE d.kind = 'similar_group' AND d.target_id = g.id)
      OR g.id IN (${RESURFACED}))`;

/**
 * 새로 계산한 묶음(`?2`) 중 지금 있는 자동 묶음과 같은 것. `e`가 지금 묶음, `g`가 요청의 묶음이다.
 * 남길 사진이 든 묶음을 찾아, 펼친 묶음이고 대표가 그 사진이고 구성원(사진, 거리, 남길 사진인지)이 하나도 다르지 않으면 같다.
 * 구성원이 휴지통에 있으면 같지 않다. 전처럼 지우고 다시 쓰면 휴지통 사진이 빠져서다. 같은 묶음은 지우지 않고 id까지 그대로 둔다.
 * 그대로 두어도 전처럼 지우고 새로 쓴 것과 모양(구성원, 대표, 남길 사진, 펼침, origin)이 같다(test/similarUnchanged.test.ts).
 */
const unchanged = (select: string) => `SELECT ${select} FROM json_each(?2) g
  CROSS JOIN json_each(g.value, '$.members') k
  CROSS JOIN similar_members km ON km.photo_id = k.value ->> 'photo_id'
  CROSS JOIN similar_groups e ON e.id = km.group_id
  WHERE k.value ->> 'keep' AND e.origin = 'auto' AND e.stacked = 1 AND e.cover_photo_id = km.photo_id
    AND NOT EXISTS (SELECT 1 FROM dismissed_suggestions d WHERE d.kind = 'similar_group' AND d.target_id = e.id)
    AND (SELECT count(*) FROM similar_members x WHERE x.group_id = e.id) = json_array_length(g.value, '$.members')
    AND NOT EXISTS (SELECT 1 FROM json_each(g.value, '$.members') n WHERE NOT EXISTS (
      SELECT 1 FROM similar_members x JOIN photos p ON p.id = x.photo_id
      WHERE x.photo_id = n.value ->> 'photo_id' AND x.group_id = e.id AND p.deleted_at IS NULL
        AND x.distance = n.value ->> 'distance' AND x.keep = n.value ->> 'keep'))`;

/** 지울 자동 묶음. 바꿀 수 있는 묶음 중 새 묶음과 같은 것은 뺀다. */
const REMOVED = `SELECT value FROM (${REPLACEABLE}) WHERE value NOT IN (${unchanged("e.id")})`;

/**
 * 폰이 계산한 묶음으로 바꾼다. `?1` change_id, `?2` 새 묶음(`[{id, members: [{photo_id, distance, keep}]}]`), `?3` 계산한 사진, `?4` 시각.
 * 첫 문장이 기록을 남기고, 나머지는 그 기록에 든 묶음만 쓴다. 새 묶음에는 휴지통에 있거나 다른 묶음에 남은 사진을 넣지 않는다.
 * 지금 묶음과 같은 새 묶음은 기록에 넣지 않고 쓰지도 않는다. 기록의 `before_json`은 지운 묶음, `after_json`은 새로 쓴 묶음뿐이라
 * `/sync`도 바뀐 묶음만 다시 준다. 바뀐 것이 없어도 기록 한 줄은 남겨 다시 보낸 요청을 알아본다(people.ts의 `personOnce`).
 */
export const replaceAutoGroups = (guards: string) => [
  `INSERT INTO person_changes (change_id, action, before_json, after_json, changed_at)
   SELECT ?1, 'similar_detect',
     json_object('similar_groups', json(${groupsNow(REMOVED)}),
       'similar_members', json(${membersNow(`SELECT photo_id AS value FROM similar_members WHERE group_id IN (${REMOVED})`)})),
     json_object('similar_groups', json(ifnull((SELECT json_group_object(g.value ->> 'id', NULL) FROM json_each(?2) g
         WHERE g.value ->> 'id' NOT IN (${unchanged("g.value ->> 'id'")})), '{}')),
       'similar_members', json('{}')),
     ?4
   WHERE ${guards}`,
  `${REMOVE.members} WHERE group_id IN (
     SELECT g.key FROM person_changes c, json_each(c.before_json, '$.similar_groups') g WHERE c.change_id = ?1)`,
  `${REMOVE.groups} WHERE id IN (
     SELECT g.key FROM person_changes c, json_each(c.before_json, '$.similar_groups') g WHERE c.change_id = ?1)`,
  // 대표 사진은 남길 사진으로 시작한다. 그 사진을 넣지 못했으면 FIX_GROUPS가 다시 고른다.
  `INSERT INTO similar_groups (id, stacked, cover_photo_id, origin)
   SELECT g.value ->> 'id', 1, (SELECT m.value ->> 'photo_id' FROM json_each(g.value, '$.members') m WHERE m.value ->> 'keep'), 'auto'
   FROM json_each(?2) g WHERE g.value ->> 'id' IN (${RECORD_GROUPS})`,
  `INSERT INTO similar_members (group_id, photo_id, distance, keep)
   SELECT g.value ->> 'id', p.id, m.value ->> 'distance', m.value ->> 'keep'
   FROM json_each(?2) g, json_each(g.value, '$.members') m JOIN photos p ON p.id = m.value ->> 'photo_id'
   WHERE g.value ->> 'id' IN (${RECORD_GROUPS})
     AND p.deleted_at IS NULL AND NOT EXISTS (SELECT 1 FROM similar_members x WHERE x.photo_id = p.id)`,
  ...FIX_GROUPS,
  RECORD_AFTER,
  // 보냈지만 어느 새 묶음에도 들어가지 않은 사진. 그대로 둔 묶음의 사진은 들어가 있다.
  `UPDATE person_changes SET after_json = json_set(after_json, '$.skipped', json((
     SELECT json_group_array(m.value ->> 'photo_id') FROM json_each(?2) g, json_each(g.value, '$.members') m
     WHERE g.value ->> 'id' IN (SELECT k.key FROM json_each(person_changes.after_json, '$.similar_groups') k)
       AND NOT EXISTS (SELECT 1 FROM similar_members x WHERE x.photo_id = m.value ->> 'photo_id' AND x.group_id = g.value ->> 'id'))))
   WHERE change_id = ?1`,
];

/**
 * 되돌릴 때 `before_json`대로 쓴다. `?1` change_id, `?2` 이번 되돌리기의 표시다(changes.ts의 `undoChange`).
 * 기록의 묶음과 사진의 행을 모두 지우고, 있던 행을 다시 쓴다. 대표 사진이 구성원보다 먼저 있어야 해서 묶음을 먼저 쓴다.
 */
const undoEntries = (table: "similar_groups" | "similar_members") =>
  `FROM person_changes c, json_each(c.before_json, '$.${table}') t WHERE c.change_id = ?1 AND c.undone_at = ?2`;
export const UNDO_SIMILAR = [
  `${REMOVE.members} WHERE photo_id IN (SELECT t.key ${undoEntries("similar_members")})
     OR group_id IN (SELECT t.key ${undoEntries("similar_groups")})`,
  `${REMOVE.groups} WHERE id IN (SELECT t.key ${undoEntries("similar_groups")} AND t.type = 'null')`,
  `INSERT INTO similar_groups (id, stacked, cover_photo_id, origin)
   SELECT t.key, t.value ->> 'stacked', t.value ->> 'cover_photo_id', t.value ->> 'origin' ${undoEntries("similar_groups")} AND t.type <> 'null'
   ON CONFLICT (id) DO UPDATE SET stacked = excluded.stacked, cover_photo_id = excluded.cover_photo_id, origin = excluded.origin`,
  `INSERT INTO similar_members (group_id, photo_id, distance, keep)
   SELECT t.value ->> 'group_id', t.key, t.value ->> 'distance', t.value ->> 'keep' ${undoEntries("similar_members")} AND t.type <> 'null'`,
];

/**
 * 되돌리면 안 되는 사진(JSON 배열). people.ts의 `PERSON_UNDO_STATUS`에 들어가고 `c`가 그 기록이다.
 * - 지금 값이 그 변경 직후와 다른 구성원의 사진. 그 뒤에 다른 변경이나 다시 계산이 그 사진을 옮겼다
 * - 지금 값이 그 변경 직후와 다른 묶음의 사진. 그 뒤에 풀거나 대표를 바꿨다
 * - 되살릴 행이 가리키는 사진이 완전히 지워졌다
 */
export const SIMILAR_MOVED = `(SELECT json_group_array(DISTINCT photo) FROM (
    SELECT t.key AS photo FROM json_each(c.after_json, '$.similar_members') t WHERE t.value IS NOT json(${memberRow("t.key")})
    UNION ALL SELECT m.key FROM json_each(c.after_json, '$.similar_groups') g, json_each(c.after_json, '$.similar_members') m
      WHERE m.value ->> 'group_id' = g.key AND g.value IS NOT json(${groupRow("g.key")})
    UNION ALL SELECT t.key FROM json_each(c.before_json, '$.similar_members') t
      WHERE t.type <> 'null' AND NOT EXISTS (SELECT 1 FROM photos WHERE id = t.key)
    UNION ALL SELECT t.value ->> 'cover_photo_id' FROM json_each(c.before_json, '$.similar_groups') t
      WHERE t.type <> 'null' AND NOT EXISTS (SELECT 1 FROM photos WHERE id = t.value ->> 'cover_photo_id')))`;

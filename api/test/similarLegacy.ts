import { FIX_GROUPS, RECORD_AFTER, RECORDED } from "../src/similar.ts";

/**
 * 바뀌지 않은 묶음도 지우고 다시 쓰던 때(d474d0c)의 `replaceAutoGroups`를 그대로 얼려 둔 것. test/similarUnchanged.test.ts만 쓴다.
 * 지금 코드가 같은 입력에 같은 모양의 묶음을 남기는지 견주는 기준이다. 지금 코드를 따라 고치지 않는다.
 */
const groupRow = (id: string) =>
  `(SELECT json_object('stacked', stacked, 'cover_photo_id', cover_photo_id, 'origin', origin) FROM similar_groups WHERE id = ${id})`;
const memberRow = (photo: string) =>
  `(SELECT json_object('group_id', group_id, 'distance', distance, 'keep', keep) FROM similar_members WHERE photo_id = ${photo}
    ORDER BY group_id LIMIT 1)`;
const groupsNow = (ids: string) => `(SELECT json_group_object(value, json(${groupRow("value")})) FROM (${ids}))`;
const membersNow = (ids: string) => `(SELECT json_group_object(value, json(${memberRow("value")})) FROM (${ids}))`;

const REPLACEABLE = `SELECT g.id AS value FROM similar_groups g WHERE g.origin = 'auto'
  AND NOT EXISTS (SELECT 1 FROM dismissed_suggestions d WHERE d.kind = 'similar_group' AND d.target_id = g.id)
  AND EXISTS (SELECT 1 FROM similar_members m WHERE m.group_id = g.id AND m.photo_id IN (SELECT value FROM json_each(?3)))`;

export const legacyReplaceAutoGroups = (guards: string) => [
  `INSERT INTO person_changes (change_id, action, before_json, after_json, changed_at)
   SELECT ?1, 'similar_detect',
     json_object('similar_groups', json(${groupsNow(REPLACEABLE)}),
       'similar_members', json(${membersNow(`SELECT photo_id AS value FROM similar_members WHERE group_id IN (${REPLACEABLE})`)})),
     json_object('similar_groups', json((SELECT json_group_object(g.value ->> 'id', NULL) FROM json_each(?2) g)),
       'similar_members', json('{}')),
     ?4
   WHERE ${guards}`,
  `DELETE FROM similar_members WHERE group_id IN (
     SELECT g.key FROM person_changes c, json_each(c.before_json, '$.similar_groups') g WHERE c.change_id = ?1)`,
  `DELETE FROM similar_groups WHERE id IN (
     SELECT g.key FROM person_changes c, json_each(c.before_json, '$.similar_groups') g WHERE c.change_id = ?1)`,
  `INSERT INTO similar_groups (id, stacked, cover_photo_id, origin)
   SELECT g.value ->> 'id', 1, (SELECT m.value ->> 'photo_id' FROM json_each(g.value, '$.members') m WHERE m.value ->> 'keep'), 'auto'
   FROM json_each(?2) g WHERE ${RECORDED}`,
  `INSERT INTO similar_members (group_id, photo_id, distance, keep)
   SELECT g.value ->> 'id', p.id, m.value ->> 'distance', m.value ->> 'keep'
   FROM json_each(?2) g, json_each(g.value, '$.members') m JOIN photos p ON p.id = m.value ->> 'photo_id'
   WHERE p.deleted_at IS NULL AND NOT EXISTS (SELECT 1 FROM similar_members x WHERE x.photo_id = p.id) AND ${RECORDED}`,
  ...FIX_GROUPS,
  RECORD_AFTER,
  `UPDATE person_changes SET after_json = json_set(after_json, '$.skipped', json((
     SELECT json_group_array(m.value ->> 'photo_id') FROM json_each(?2) g, json_each(g.value, '$.members') m
     WHERE NOT EXISTS (SELECT 1 FROM similar_members x WHERE x.photo_id = m.value ->> 'photo_id' AND x.group_id = g.value ->> 'id'))))
   WHERE change_id = ?1`,
];

/**
 * 인물 탭의 변경 기록(`person_changes`)을 쓰고 되돌리는 SQL. 사진에 붙은 태그는 `changes.ts`가 같은 change_id로 맡는다.
 *
 * 기록의 모양은 `photo_changes`처럼 테이블 이름 아래에 행의 id마다 값을 담고, 없는 행은 null이다.
 * - `tags`: `{"tag-mom": {"kind": "person", "name": "엄마", "status": "fixed"}}`
 * - `faces`: `{"face-a-1": {"tag_id": "tag-mom"}}`. 얼굴은 늘 있는 행이라 사람만 바뀐다
 * - `dismissed_suggestions`: `{"hidden_person": {"tag-mom": {"dismissed_at": "..."}}}`. 키가 종류와 대상 둘이라 한 단계 더 들어간다
 *
 * 바꿀 때는 `after_json`대로, 되돌릴 때는 `before_json`대로 같은 SQL로 쓴다.
 */

/** 인물 탭에서 다루는 태그의 종류. */
export const PERSON_KINDS = "('person', 'pet')";

/** 기록의 테이블 하나를 행마다 읽는다. `claimed`의 뜻은 `changes.ts`의 `touchFolders`와 같다. */
const entries = (source: Source, table: string, claimed: Claimed) =>
  `FROM person_changes c, json_each(c.${source}, '$.${table}') t WHERE c.change_id = ?1 ${claimed}`;

const dismissedEntries = (source: Source, claimed: Claimed) =>
  `FROM person_changes c, json_each(c.${source}, '$.dismissed_suggestions') k, json_each(k.value) t
   WHERE c.change_id = ?1 ${claimed}`;

/**
 * 기록에서 null인 사람 중 이제 아무 사진과 얼굴에도 쓰지 않는 사람. 합칠 때 없어지는 사람과, 이름을 붙이며 만든 사람을 되돌릴 때다.
 * 그사이에 다른 사진에도 붙인 이름이면 남긴다. 지우면 그 사진의 태그까지 사라진다.
 */
const unusedTags = (source: Source, claimed: Claimed) => `SELECT t.key ${entries(source, "tags", claimed)} AND t.type = 'null'
  AND NOT EXISTS (SELECT 1 FROM photo_tags WHERE tag_id = t.key) AND NOT EXISTS (SELECT 1 FROM faces WHERE tag_id = t.key)`;

type Source = "before_json" | "after_json";
type Claimed = "" | "AND c.undone_at = ?2";

/**
 * 기록대로 쓰는 문장. 모두 `?1`이 change_id이고, 되돌릴 때는 `?2`가 이번 되돌리기의 표시다.
 * `first`는 사진의 태그를 쓰기 전에, `last`는 그 뒤에 실행한다. 사진에 붙일 사람이 먼저 있어야 하고,
 * 없앨 사람은 사진과 얼굴에서 떼어 낸 뒤에야 쓰지 않는 사람인지 알 수 있다.
 */
export function personWrites(source: Source, claimed: Claimed = ""): { first: string[]; last: string[] } {
  return {
    first: [
      `INSERT INTO tags (id, kind, name, status)
       SELECT t.key, t.value ->> 'kind', t.value ->> 'name', t.value ->> 'status' ${entries(source, "tags", claimed)} AND t.type <> 'null'
       ON CONFLICT (id) DO UPDATE SET name = excluded.name`,
    ],
    last: [
      `UPDATE faces SET tag_id = t.value ->> 'tag_id' ${entries(source, "faces", claimed)} AND faces.id = t.key`,
      `INSERT INTO dismissed_suggestions (kind, target_id, dismissed_at)
       SELECT k.key, t.key, t.value ->> 'dismissed_at' ${dismissedEntries(source, claimed)} AND t.type <> 'null'
       ON CONFLICT DO NOTHING`,
      // 없어지는 사람을 숨긴 기록도 지운다. 그 사람을 되돌릴 때 함께 돌아오게 합치기는 숨긴 기록을 따로 남긴다.
      `${REMOVE.dismissed} WHERE (kind, target_id) IN (SELECT k.key, t.key ${dismissedEntries(source, claimed)} AND t.type = 'null')
       OR (kind = 'hidden_person' AND target_id IN (${unusedTags(source, claimed)}))`,
      `${REMOVE.tags} WHERE id IN (${unusedTags(source, claimed)})`,
    ],
  };
}

/** 테이블 이름을 그대로 적는다. test/safety.test.ts가 이 두 테이블 말고는 지우는 SQL이 없는지 글자로 확인한다. */
const REMOVE = {
  dismissed: "DELETE FROM dismissed_suggestions",
  tags: "DELETE FROM tags",
};

/**
 * 되돌릴 수 있는지. 이름 붙이기와 합치기만 되돌린다. 이름 바꾸기와 숨기기는 앱이 반대로 한 번 더 보낸다.
 * - `moved`: 그 뒤에 다른 사람에게 간 얼굴의 사진 id(JSON 배열). 되돌리면 그 사람의 얼굴을 가져오게 된다.
 *   사진째 지워진 얼굴은 돌려놓을 것이 없어 보지 않는다. 그 사진은 `photo_changes`의 기록이 알린다
 * - `taken`: 되살릴 사람의 이름을 그 뒤에 같은 종류의 다른 사람이 쓰면 그 사람(JSON). 같은 이름이 둘이 된다
 */
export const PERSON_UNDO_STATUS = `
  SELECT c.undone_at,
    (SELECT json_group_array(DISTINCT x.photo_id) FROM json_each(c.after_json, '$.faces') f
     JOIN faces x ON x.id = f.key WHERE x.tag_id IS NOT f.value ->> 'tag_id') AS moved,
    (SELECT json_object('id', o.id, 'kind', o.kind, 'name', o.name, 'status', o.status, 'created_at', o.created_at)
     FROM json_each(c.before_json, '$.tags') t JOIN tags o ON o.kind = t.value ->> 'kind' AND o.name = t.value ->> 'name' AND o.id <> t.key
     WHERE t.type <> 'null' LIMIT 1) AS taken
  FROM person_changes c WHERE c.change_id = ?1 AND c.action IN ('name', 'merge')`;

/** 되돌리면 안 되는 이유가 있는 기록. `PERSON_UNDO_STATUS`와 함께 고친다. */
export const PERSON_UNDO_BLOCKED = `EXISTS (SELECT 1 FROM (${PERSON_UNDO_STATUS}) WHERE moved <> '[]' OR taken IS NOT NULL)`;

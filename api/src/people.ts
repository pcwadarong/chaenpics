/**
 * 인물 탭의 변경 기록(`person_changes`)을 쓰고 되돌리는 SQL. 사진에 붙은 태그는 `changes.ts`가 같은 change_id로 맡는다.
 *
 * 기록의 모양은 `photo_changes`처럼 테이블 이름 아래에 행의 id마다 값을 담고, 없는 행은 null이다.
 * - `tags`: `{"tag-mom": {"kind": "person", "name": "엄마", "status": "fixed"}}`
 * - `faces`: `{"face-a-1": {"tag_id": "tag-mom"}}`. 사람만 바뀐다. 폰이 찾은 얼굴을 더하는 기록(`detect`)만 없던 행(null)에서 시작한다.
 *   `detect`의 `after_json`에는 빈 벡터를 채운 얼굴 id(`filled`), 다른 사진이 써서 건너뛴 id(`skipped`),
 *   위치가 달라 채우지 않은 id(`mismatched`)도 배열로 남는다. 벡터 자체는 기록에 두지 않는다
 * - `dismissed_suggestions`: `{"hidden_person": {"tag-mom": {"dismissed_at": "..."}}}`. 키가 종류와 대상 둘이라 한 단계 더 들어간다
 *
 * 바꿀 때는 `after_json`대로, 되돌릴 때는 `before_json`대로 같은 SQL로 쓴다.
 */

import type { ChangeRequest, Linked } from "./changes.ts";
import { ApiError } from "./errors.ts";
import { FOLDER_UNDOABLE, FOLDERS_MOVED } from "./folderChanges.ts";
import { SIMILAR_MOVED, USER_ACTIONS } from "./similar.ts";

/** 인물 탭에서 다루는 태그의 종류. */
export const PERSON_KINDS = "('person', 'pet')";

/** 직접 만드는 태그의 종류. 셋을 통틀어 같은 이름은 하나뿐이다. */
export const CREATABLE_KINDS = "('topic', 'occasion', 'mood')";

/**
 * `POST /changes/:id/undo`로 되돌리는 기록. 이름 바꾸기, 숨기기, 임시 태그 남기기, 정리 화면의 다시 추천 안 함(`routes/cleanup.ts`)은 `revision`을 바꾸려고만 남긴다.
 * 폰이 찾은 얼굴 더하기(`detect`)는 `revision`과, 다시 보낸 요청에 같은 결과를 주려고 남긴다.
 * 임시 태그 지우기(`routes/temporaryTags.ts`)도 사람이 아닌 태그지만, 없앤 태그를 되살리는 방법이 같아서 이 기록을 쓴다.
 * 비슷한 사진 묶음을 사용자가 바꾼 기록(`similar.ts`의 `USER_ACTIONS`)도 같은 길로 되돌린다. 폰이 계산해 올린 묶음(`similar_detect`)은 되돌리지 않는다.
 * 폴더만 지우기, 안의 것까지 휴지통으로, 폴더 칸 복구(`folderChanges.ts`의 `FOLDER_UNDOABLE`)도 폴더 안 사진의 기록과 같은 change_id라 함께 되돌린다.
 */
const UNDOABLE = `('name', 'unname', 'merge', 'remove_tags', ${[...FOLDER_UNDOABLE, ...USER_ACTIONS].map((action) => `'${action}'`).join(", ")})`;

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
      // 만든 날은 되살릴 때만 쓴다. 있는 태그의 만든 날은 바꾸지 않는다.
      `INSERT INTO tags (id, kind, name, status, created_at)
       SELECT t.key, t.value ->> 'kind', t.value ->> 'name', t.value ->> 'status', t.value ->> 'created_at'
       ${entries(source, "tags", claimed)} AND t.type <> 'null'
       ON CONFLICT (id) DO UPDATE SET name = excluded.name, status = excluded.status`,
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
 * 되돌릴 수 있는지. 이름 붙이기, 이름 떼기, 합치기만 되돌린다. 이름 바꾸기와 숨기기는 앱이 반대로 한 번 더 보낸다.
 * - `moved`: 그 뒤에 다른 사람에게 간 얼굴의 사진 id(JSON 배열). 되돌리면 그 사람의 얼굴을 가져오게 된다.
 *   사진째 지워진 얼굴은 돌려놓을 것이 없어 보지 않는다. 그 사진은 `photo_changes`의 기록이 알린다.
 *   이름 떼기는 그 뒤에 그 사람이 합치기로 없어졌어도 넣는다. 되돌리면 없는 사람을 얼굴과 사진에 붙이게 된다
 * - `taken`: 되살릴 사람의 이름을 그 뒤에 같은 종류의 다른 사람이 쓰면 그 사람(JSON). 같은 이름이 둘이 된다.
 *   직접 만드는 태그는 종류가 달라도 같은 이름을 하나만 쓰므로 세 종류를 하나로 본다
 * - `similar_moved`: 그 뒤에 바뀐 묶음의 사진 id(JSON 배열, `similar.ts`의 `SIMILAR_MOVED`). 되돌리면 나중 변경을 덮는다
 * - `folders_moved`: 그 뒤에 바뀐 폴더나 없어진 위 폴더의 id(JSON 배열, `folderChanges.ts`의 `FOLDERS_MOVED`)
 */
export const PERSON_UNDO_STATUS = `
  SELECT c.action, c.undone_at,
    (SELECT json_group_array(DISTINCT x.photo_id) FROM json_each(c.after_json, '$.faces') f
     JOIN faces x ON x.id = f.key WHERE x.tag_id IS NOT f.value ->> 'tag_id'
       OR (c.action = 'unname' AND NOT EXISTS (SELECT 1 FROM tags WHERE id = c.tag_id))) AS moved,
    (SELECT json_object('id', o.id, 'kind', o.kind, 'name', o.name, 'status', o.status, 'created_at', o.created_at)
     FROM json_each(c.before_json, '$.tags') t JOIN tags o ON o.name = t.value ->> 'name' AND o.id <> t.key
       AND (o.kind = t.value ->> 'kind' OR (o.kind IN ${CREATABLE_KINDS} AND t.value ->> 'kind' IN ${CREATABLE_KINDS}))
     WHERE t.type <> 'null' LIMIT 1) AS taken,
    ${SIMILAR_MOVED} AS similar_moved, ${FOLDERS_MOVED} AS folders_moved
  FROM person_changes c WHERE c.change_id = ?1 AND c.action IN ${UNDOABLE}`;

/** 되돌리면 안 되는 이유가 있는 기록. `PERSON_UNDO_STATUS`와 함께 고친다. */
export const PERSON_UNDO_BLOCKED = `EXISTS (SELECT 1 FROM (${PERSON_UNDO_STATUS}) WHERE moved <> '[]' OR taken IS NOT NULL OR similar_moved <> '[]' OR folders_moved <> '[]')`;

/** 되돌릴 기록에 이번 되돌리기의 표시를 남기는 조건. `changes.ts`의 `undoChange`가 쓴다. */
export const PERSON_UNDOABLE = `action IN ${UNDOABLE}`;

/**
 * 폰이 찾은 얼굴을 `detect` 기록대로 더한다. `?1`이 change_id, `?2`가 요청의 얼굴(JSON 배열)이다.
 * 기록에는 얼굴의 id와 사진만 남고, 위치와 벡터는 요청에서 가져온다. 벡터를 기록에 두면 얼굴마다 수 KB가 두 번 쌓인다.
 * 기록은 없던 얼굴만 담는다. 그래도 같은 id가 있으면 덮어쓰지 않는다. 벡터는 JSON 배열 글자로 둔다(`GET /faces`).
 * 다른 사진의 얼굴과 id가 겹쳐 건너뛴 id는 기록의 `skipped`(배열)에 남아 다시 보낸 요청에도 같이 알린다.
 *
 * 요청의 얼굴을 한 번 훑으며 기록의 id 목록에 있는지 `IN`으로 묻는다. SQLite는 `IN`의 목록을 한 번 만들어 찾아보지만(`LIST SUBQUERY`),
 * 기록과 요청을 `JOIN`하면 JSON 목록끼리라 색인이 없어 기록의 얼굴마다 요청을 처음부터 훑는다. 100개면 1만 행을 읽었다.
 * 더하는 순서(rowid, `GET /faces`의 순서)는 그대로 요청의 순서다. 사진 id는 요청에서 가져오는데, 기록의 사진 id도 같은 요청 글자로 만들어 같다.
 */
export const ADD_DETECTED_FACES = `INSERT INTO faces (id, photo_id, tag_id, bbox, embedding)
  SELECT f.value ->> 'id', f.value ->> 'photo_id', NULL, json(f.value -> 'bbox'), json(f.value -> 'embedding')
  FROM json_each(?2) f
  WHERE f.value ->> 'id' IN (SELECT t.key FROM person_changes c, json_each(c.after_json, '$.faces') t WHERE c.change_id = ?1 AND c.action = 'detect')
  ON CONFLICT (id) DO NOTHING`;

/**
 * 모델 없이 올라가 벡터가 빈(`[]`) 얼굴에 `detect` 기록의 `filled`대로 벡터만 채운다. `?1`이 change_id, `?2`가 요청의 얼굴이다.
 * 이름, 숨김, 위치, 사진은 그대로다. 쓰는 순간에도 비어 있을 때만 채워, 이미 찬 벡터는 덮지 않는다.
 * 기록과 요청을 잇는 방법은 `ADD_DETECTED_FACES`와 같다.
 */
export const FILL_EMPTY_EMBEDDINGS = `UPDATE faces SET embedding = json(f.value -> 'embedding')
  FROM json_each(?2) f
  WHERE f.value ->> 'id' IN (SELECT t.value FROM person_changes c, json_each(c.after_json, '$.filled') t WHERE c.change_id = ?1 AND c.action = 'detect')
    AND faces.id = f.value ->> 'id' AND typeof(faces.embedding) = 'text' AND faces.embedding = '[]'`;

/** 기록을 남기는 문장이 다른 변경의 id를 쓰지 않게 막는다. 사진의 변경과 같은 id면 기록이 섞인다. */
export const UNUSED_ID = "NOT EXISTS (SELECT 1 FROM photo_changes WHERE change_id IN (?1, 'request:' || ?1))";

/** 이번 요청이 인물 기록을 남겼을 때만 사진의 기록을 남긴다. */
export const linked = (record: (changeId: string, now: string) => D1PreparedStatement, db: D1Database): Linked => {
  const { first, last } = personWrites("after_json");
  return {
    first: (changeId, now) => [record(changeId, now), ...first.map((sql) => db.prepare(sql).bind(changeId))],
    guard: "EXISTS (SELECT 1 FROM person_changes WHERE change_id = ?1)",
    last: (changeId) => last.map((sql) => db.prepare(sql).bind(changeId)),
  };
};

/** 기록 하나로 만든 응답. 처음 응답과 다시 보낸 요청의 응답이 같은 모양이다. `undone`은 다시 보냈을 때만 준다. */
type Describe<T> = (db: D1Database, changeId: string) => Promise<T & { undone: boolean }>;

/**
 * `changes.ts`의 `changeOnce`와 같다. 앱이 정한 id로 이미 끝난 요청이면 다시 바꾸지 않고 그때의 결과를 준다.
 * 사진의 변경과 같은 `request:` 기록으로 알아봐서, 사진의 변경에 쓴 id를 인물에 쓰거나 그 반대여도 거절한다.
 */
export async function personOnce<T>(db: D1Database, request: ChangeRequest, run: () => Promise<void>, describe: Describe<T>) {
  const replay = await findReplay(db, request, describe);
  if (replay !== null) return replay;
  try {
    await run();
  } catch (error) {
    const finished = await findReplay(db, request, describe);
    if (finished !== null) return finished;
    throw error;
  }
  const { undone: _, ...result } = await describe(db, request.id);
  return result;
}

async function findReplay<T>(db: D1Database, request: ChangeRequest, describe: Describe<T>) {
  const found = (await db
    .prepare(
      `SELECT (SELECT after_json ->> 'fingerprint' FROM photo_changes WHERE change_id = 'request:' || ?1) AS fingerprint,
         EXISTS (SELECT 1 FROM photo_changes WHERE change_id = ?1) OR EXISTS (SELECT 1 FROM person_changes WHERE change_id = ?1) AS used,
         EXISTS (SELECT 1 FROM person_changes WHERE change_id = ?1) AS person`,
    )
    .bind(request.id)
    .first<{ fingerprint: string | null; used: 0 | 1; person: 0 | 1 }>())!;
  const reused = new ApiError(409, "change_id_reused", { change_id: request.id });
  if (found.fingerprint === null) {
    if (found.used === 1) throw reused;
    return null;
  }
  if (found.fingerprint !== request.fingerprint || found.person === 0) throw reused;
  return { ...(await describe(db, request.id)), replayed: true };
}

/**
 * 확인한 것과 쓰는 순간의 상태가 다르면 기록이 남지 않고 아무것도 바뀌지 않는다. 다시 확인해서 이유를 알리고,
 * 이유가 없으면(그사이에 바뀌었다가 돌아왔으면) 한 번 더 한다.
 */
export async function retrying(db: D1Database, changeId: string, attempt: () => Promise<void>) {
  for (let tries = 0; tries < 3; tries++) {
    await attempt();
    if ((await db.prepare("SELECT 1 FROM person_changes WHERE change_id = ?").bind(changeId).first()) !== null) return;
  }
  // 다른 쓰기와 세 번 겹쳤다. 아무것도 바뀌지 않았으니 앱이 같은 change_id로 다시 보내면 된다.
  throw new ApiError(409, "write_conflict");
}

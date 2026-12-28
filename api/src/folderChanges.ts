/**
 * 폴더를 바꾸는 기록(`person_changes`)을 쓰고 되돌리는 SQL. 폴더 안 사진의 기록은 `changes.ts`가 같은 change_id로 `photo_changes`에 남긴다.
 *
 * 기록의 모양은 people.ts 머리말의 규칙과 같다. 테이블 이름 아래에 폴더 id마다 바뀌는 칸의 값을 담는다.
 * 예: `{"folders": {"folder-jeju": {"parent_id": "folder-travel", "name": "2026.10 제주", "sort_order": 0, "deleted_at": null}}}`
 * 바꿀 때는 `after_json`대로, 되돌릴 때는 `before_json`대로 같은 SQL로 쓴다.
 */

import { LIVE_FOLDER, LIVE_FOLDER_IDS } from "./photo.ts";
import { MAX_NAME_LENGTH } from "./validate.ts";

/** 폴더만 지우기와 빈 폴더 지우기(`POST /folders/:id/remove`). 바로 든 사진과 바로 아래 폴더를 한 칸 위로 올린다. */
export const FOLDER_REMOVE = "folder_remove";

/**
 * 안의 것까지 휴지통으로(`POST /folders/:id/trash`). 하위 폴더 전부에 지운 시각과 이 change_id(`trash_change_id`)를 적는다.
 * `after_json`의 `folder_id`가 묶음의 맨 위 폴더다. 휴지통 사진의 `trash_folder_id`(photo.ts)가 이 값을 읽는다.
 */
export const FOLDER_TRASH = "folder_trash";

/** 휴지통의 폴더 칸 복구(`POST /folders/:id/restore`). `after_json`의 `trash_change_id`가 되살린 묶음이다. */
export const FOLDER_RESTORE = "folder_restore";

/**
 * 사진이 남지 않은 폴더 칸을 휴지통에서 빼기(`POST /folders/:id/trash/clear`). 묶음 표시만 비우고 되돌리지 않는다.
 * `/sync`가 휴지통의 폴더 칸을 다시 주게 하려고 남긴다.
 */
export const FOLDER_TRASH_CLEAR = "folder_trash_clear";

/**
 * 여행 폴더의 블로그 글 주소를 붙이고, 바꾸고, 빼기(`PATCH /folders/:id/blog_url`). 기록은 `folders`가 아니라 `folder_blogs` 아래에 둔다.
 * 예: `{"folder_blogs": {"folder-jeju": {"blog_url": "https://example.com/post"}}}`. 없던 주소는 null이다.
 * `folders` 아래에 두면 위의 폴더 기록을 쓰는 문장이 이 줄의 자리와 이름을 null로 쓴다.
 */
export const FOLDER_BLOG = "folder_blog";

/** `POST /changes/:id/undo`로 되돌리는 폴더 기록. */
export const FOLDER_UNDOABLE = [FOLDER_REMOVE, FOLDER_TRASH, FOLDER_RESTORE, FOLDER_BLOG];

/** 폴더를 바꾸는 인물 기록의 동작. `/sync`가 폴더를 통째로 다시 줄지 정할 때 본다. */
export const FOLDER_ACTIONS = `(${[...FOLDER_UNDOABLE, FOLDER_TRASH_CLEAR].map((action) => `'${action}'`).join(", ")})`;

/** 폴더만 지우기의 기록에는 `trash_change_id`가 없다. 없으면 null로 쓴다. */
export type FolderValue = {
  parent_id: string | null;
  name: string;
  sort_order: number;
  deleted_at: string | null;
  trash_change_id?: string | null;
};

type Source = "before_json" | "after_json";
type Claimed = "" | "AND c.undone_at = ?2";

/**
 * 같은 자리에 이미 있는 이름이면 뒤에 번호를 붙인다("1일차 (2)"). 인물 탭의 "박채원(2)"과 같은 방식이고, 비는 번호 중 가장 작은 것을 쓴다.
 * 이름 길이 한도(`MAX_NAME_LENGTH`)를 넘으면 원래 이름의 뒤를 잘라 번호를 붙인다.
 */
export function freeName(name: string, taken: Set<string>): string {
  if (!taken.has(name)) return name;
  for (let k = 2; ; k++) {
    const suffix = ` (${k})`;
    const candidate = [...name].slice(0, MAX_NAME_LENGTH - suffix.length).join("") + suffix;
    if (!taken.has(candidate)) return candidate;
  }
}

/**
 * 기록대로 폴더를 쓰는 문장. 같은 자리의 이름 겹침은 줄마다 바로 확인되므로(유니크 인덱스) 순서가 중요하다.
 * 1. 지워질 폴더를 먼저 지운다. 올라오는 하위 폴더가 그 폴더와 이름이 같을 수 있다
 * 2. 살아 있는 채로 자리만 옮기는 폴더. 되돌릴 때 위에 남은 하위 폴더가 먼저 비켜야 다시 살아나는 폴더가 제 이름을 쓴다
 * 3. 다시 살아나는 폴더. `?3`(JSON 객체)에 폴더 id마다 겹쳐서 바꾼 이름이 있으면 그 이름을 쓴다
 * 4. 사진이나 폴더가 들고 난 위 폴더의 시각(`changes.ts`의 `touchFolders`와 같은 규칙)
 * 5. 블로그 글 주소(`FOLDER_BLOG`). 살아 있는 폴더에만 쓴다. 다른 폴더 기록에는 이 값이 없어서 주소를 건드리지 않는다
 * 모두 `?1`이 change_id, `?2`가 되돌리기의 표시, `?4`가 지금 시각이다. 네 자리를 모두 묶는다. 바꿀 때는 `?2`가 비어 있다.
 */
export function folderWrites(source: Source, claimed: Claimed = ""): string[] {
  const entries = `FROM person_changes c, json_each(c.${source}, '$.folders') t WHERE c.change_id = ?1 ${claimed}`;
  const write = (which: string) => `
    UPDATE folders SET parent_id = t.value ->> 'parent_id', name = ifnull((SELECT n.value FROM json_each(?3) n WHERE n.key = t.key), t.value ->> 'name'),
      sort_order = t.value ->> 'sort_order', deleted_at = t.value ->> 'deleted_at',
      trash_change_id = t.value ->> 'trash_change_id', updated_at = max(updated_at, ?4)
    ${entries} AND folders.id = t.key AND ${which}`;
  return [
    write("t.value ->> 'deleted_at' IS NOT NULL"),
    write(`t.value ->> 'deleted_at' IS NULL AND folders.${LIVE_FOLDER}`),
    write("t.value ->> 'deleted_at' IS NULL AND folders.deleted_at IS NOT NULL"),
    `UPDATE folders SET updated_at = max(updated_at, ?4) WHERE id IN (
       SELECT t.value ->> 'parent_id' FROM person_changes c, json_each(c.before_json, '$.folders') t WHERE c.change_id = ?1 ${claimed}
       UNION SELECT t.value ->> 'parent_id' FROM person_changes c, json_each(c.after_json, '$.folders') t WHERE c.change_id = ?1 ${claimed})
       AND ${LIVE_FOLDER}`,
    `UPDATE folders SET blog_url = t.value ->> 'blog_url', updated_at = max(updated_at, ?4)
     FROM person_changes c, json_each(c.${source}, '$.folder_blogs') t WHERE c.change_id = ?1 ${claimed}
       AND folders.id = t.key AND folders.${LIVE_FOLDER}`,
  ];
}

/**
 * 되돌리면 안 되는 폴더(JSON 배열). people.ts의 `PERSON_UNDO_STATUS`에 들어가고 `c`가 그 기록이다.
 * - 지금 값이 그 변경 직후와 다른 폴더. 그 뒤에 이름을 바꿨거나, 지웠거나, 자리를 옮겼거나, 휴지통 묶음이 바뀌었다
 * - 되살릴 폴더가 들어갈 위 폴더가 그 뒤에 지워졌다. 되돌리면 지운 폴더 안에 살아 있는 폴더가 생겨 아무 데도 보이지 않는다
 *   같은 기록이 함께 되살리는 폴더는 괜찮다
 * - 되돌리면 다시 지워질 폴더(복구를 되돌림)에 그 뒤에 생긴 살아 있는 하위 폴더, 또는 이 기록 밖의 휴지통 밖 사진이 든 폴더.
 *   되돌리면 그 폴더와 사진이 지운 폴더 안에 갇혀 아무 데도 보이지 않는다
 * - 블로그 글 주소가 그 변경 직후와 다르거나 그 뒤에 지운 폴더. 되돌리면 다른 기기에서 바꾼 주소를 덮는다
 */
export const FOLDERS_MOVED = `(SELECT json_group_array(DISTINCT folder) FROM (
    SELECT t.key AS folder FROM json_each(c.after_json, '$.folders') t LEFT JOIN folders f ON f.id = t.key
    WHERE f.id IS NULL OR f.parent_id IS NOT t.value ->> 'parent_id' OR f.name IS NOT t.value ->> 'name'
      OR f.deleted_at IS NOT t.value ->> 'deleted_at' OR f.trash_change_id IS NOT t.value ->> 'trash_change_id'
    UNION ALL SELECT t.value ->> 'parent_id' FROM json_each(c.before_json, '$.folders') t
    WHERE t.value ->> 'deleted_at' IS NULL AND t.value ->> 'parent_id' NOT IN (${LIVE_FOLDER_IDS})
      AND t.value ->> 'parent_id' NOT IN (
        SELECT k.key FROM json_each(c.before_json, '$.folders') k WHERE k.value ->> 'deleted_at' IS NULL)
    UNION ALL SELECT ch.id FROM json_each(c.before_json, '$.folders') t JOIN folders ch ON ch.parent_id = t.key AND ch.${LIVE_FOLDER}
    WHERE t.value ->> 'deleted_at' IS NOT NULL AND ch.id NOT IN (SELECT k.key FROM json_each(c.before_json, '$.folders') k)
    UNION ALL SELECT ph.folder_id FROM json_each(c.before_json, '$.folders') t JOIN photos ph ON ph.folder_id = t.key AND ph.deleted_at IS NULL
    WHERE t.value ->> 'deleted_at' IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM photo_changes x WHERE x.change_id = c.change_id AND x.photo_id = ph.id)
    UNION ALL SELECT t.key FROM json_each(c.after_json, '$.folder_blogs') t LEFT JOIN folders f ON f.id = t.key
    WHERE f.id IS NULL OR f.deleted_at IS NOT NULL OR f.blog_url IS NOT t.value ->> 'blog_url'))`;

/**
 * 되돌리기가 다시 살리는 폴더 id(`?1`이 change_id). `changes.ts`가 되돌릴 사진이 지운 폴더로 가는지 볼 때 이 폴더도 살아 있는 것으로 본다.
 * 같은 트랜잭션에서 함께 살아나고, 살리지 못하면 사진도 되돌리지 않는다.
 */
export const REVIVED_FOLDER_IDS = `SELECT t.key FROM person_changes c, json_each(c.before_json, '$.folders') t
  WHERE c.change_id = ?1 AND t.value ->> 'deleted_at' IS NULL`;

/**
 * 되돌릴 때 이름이 겹치는 폴더의 새 이름(JSON 객체, `folderWrites`의 `?3`). 되돌리는 사이 같은 자리에 같은 이름을 새로 만들었으면
 * 번호를 붙인다(`freeName`). 이 기록이 함께 옮기는 폴더는 비켜 가므로 견주지 않는다.
 * 읽은 뒤 쓰기 전에 그 이름이 생기면 유니크 인덱스가 트랜잭션 전체를 막고, `undoChange`가 다시 읽는다.
 */
export async function revivedNames(db: D1Database, changeId: string): Promise<string> {
  type Row = { id: string; parent_id: string | null; name: string; moving: 0 | 1 };
  const { results } = await db
    .prepare(
      `WITH moving AS (SELECT t.key AS id, t.value ->> 'parent_id' AS parent_id, t.value ->> 'name' AS name
         FROM person_changes c, json_each(c.before_json, '$.folders') t
         WHERE c.change_id = ?1 AND c.undone_at IS NULL AND t.value ->> 'deleted_at' IS NULL)
       SELECT id, parent_id, name, 1 AS moving FROM moving
       UNION ALL SELECT f.id, f.parent_id, f.name, 0 FROM folders f
       WHERE f.${LIVE_FOLDER} AND f.id NOT IN (SELECT id FROM moving)
         AND ifnull(f.parent_id, '') IN (SELECT ifnull(parent_id, '') FROM moving)
       ORDER BY moving, id`,
    )
    .bind(changeId)
    .all<Row>();
  const taken = new Map<string, Set<string>>();
  const takenAt = (parent: string | null) => taken.get(parent ?? "") ?? taken.set(parent ?? "", new Set()).get(parent ?? "")!;
  const renamed: Record<string, string> = {};
  for (const { id, parent_id, name, moving } of results) {
    const names = takenAt(parent_id);
    const free = moving === 1 ? freeName(name, names) : name;
    if (free !== name) renamed[id] = free;
    names.add(free);
  }
  return JSON.stringify(renamed);
}

/** D1이 유니크 인덱스에 막혀 트랜잭션 전체를 되돌렸는지. 이름을 다시 정해 한 번 더 하면 된다. */
export const isNameConflict = (error: unknown) =>
  error instanceof Error && error.message.includes("UNIQUE constraint failed: index 'folders_sibling_name'");

import { Hono } from "hono";
import { z } from "zod";
import { DAY, isDay } from "../changes.ts";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { FOLDER_ACTIONS } from "../folderChanges.ts";
import { LIST_COLUMNS, LIVE_FOLDER, toPhoto, type PhotoRow } from "../photo.ts";
import { bindUsed } from "../similar.ts";
import { toUtcSeconds, utcTime } from "../validate.ts";
import { CLEANUP_LISTED } from "./cleanup.ts";
import { FOLDER_RENAME, toFolder, TRASHED_FOLDERS, type FolderRow } from "./folders.ts";
import { HAS_EMBEDDING, HIDDEN_LISTED, toListedFace } from "./people.ts";

/**
 * 바뀐 것만 주는 `GET /sync`(docs/CACHING.md 5-2). 표는 새로 만들지 않고, 이미 있는 기록의 rowid를 토큰에 담아 그 뒤를 읽는다.
 * - `photo_changes`: 사진의 값, 휴지통, 복구, 라이브 끄고 켜기, 메모, 링크, 사진의 태그. 하루 메모는 `day:날짜` 줄이다
 * - `person_changes`: 얼굴, 사람과 태그, 숨김과 다시 추천 안 함, 비슷한 사진 묶음
 * - `purge_log`: 완전히 지운 사진
 * - `photos`, `tags`, `folders`의 rowid: 기록 없이 더해지는 새 사진, 새 태그와 반려동물, 새 폴더
 * - 폴더 이름 바꾸기는 `photo_changes`에 사진 없는 줄(`folder_rename`)로 남는다
 * - 폴더 지우기, 휴지통으로 보내기와 복구, 폴더 칸 빼기는 `person_changes`에 폴더 기록(`folderChanges.ts`)으로 남는다
 * 기록과 `purge_log`는 줄을 지우지 않아 rowid가 늘기만 한다. 되돌리기는 줄을 더하지 않고 `undone_at`만 채워서 따로 읽는다(`UNDO_LAG_SECONDS`).
 */

/**
 * 되돌리기는 Worker가 요청을 받은 시각을 `undone_at`에 적고, D1의 쓰기는 그 뒤에 끝난다(changes.ts의 `undoChange`).
 * 그래서 토큰을 만든 뒤에 끝난 되돌리기의 시각이 토큰의 시각(D1의 시계)보다 앞설 수 있다. 토큰의 시각에서 이만큼 앞까지 되돌린 줄을 다시 읽는다.
 * 겹쳐 받아도 지금 값을 다시 넣을 뿐이다. 5분은 시각을 정한 뒤 쓰기가 끝나기까지의 지연과 두 시계의 차이를 넉넉히 덮게 잡은 어림이다.
 */
const UNDO_LAG_SECONDS = 300;

/**
 * 한 번에 주는 사진의 수. 넘으면 전체 받기가 낫다고 답한다. 목록 한 장(page.ts의 `PAGE_SIZE`)과 같은 까닭으로,
 * Worker 무료 플랜의 CPU 10ms 안에 JSON을 만들 수 있는 크기다. 사진마다 태그, 메모, 링크가 더 붙는다.
 */
const MAX_PHOTOS = 1_000;
/** 얼굴은 벡터를 빼면 한 개가 0.2KB 안쪽이라, 5,000개가 사진 1,000장(약 1.1MB)과 비슷한 크기다(어림). */
const MAX_FACES = 5_000;

/** 토큰의 rowid 자리와 그 줄의 id. 줄이 없으면 `[0, null]`이다. */
const anchor = z.tuple([z.int().nonnegative(), z.string().nullable()]);
const tokenShape = z.strictObject({
  v: z.literal(1),
  /** D1의 시각. 되돌리기를 읽는 시작점이다. */
  at: utcTime,
  photo_changes: anchor,
  person_changes: anchor,
  purge_log: anchor,
  photos: anchor,
  tags: anchor,
  folders: anchor,
});
type Token = z.infer<typeof tokenShape>;
type Anchored = Exclude<keyof Token, "v" | "at">;

/** 줄마다 다른 글자. `photo_changes`는 키가 둘이라 이어 붙인다. */
const ANCHOR_ID: Record<Anchored, string> = {
  photo_changes: "change_id || ' ' || photo_id",
  person_changes: "change_id",
  purge_log: "photo_id",
  photos: "id",
  tags: "id",
  folders: "id",
};
const ANCHORED = Object.keys(ANCHOR_ID) as Anchored[];

/** 아래 SQL의 자리. 1~7은 토큰의 rowid와 되돌리기를 읽는 시작 시각이고, 8부터는 토큰 줄의 id(`ANCHORED` 순서)다. */
const PARAM = {
  photo_changes: 1,
  undoneSince: 2,
  person_changes: 3,
  purge_log: 4,
  photos: 5,
  tags: 6,
  folders: 7,
} as const;
const idParam = (table: Anchored) => 8 + ANCHORED.indexOf(table);

/** 앱은 토큰을 풀지 않고 그대로 돌려준다. 주소에 그대로 넣을 수 있게 base64url로 만든다. */
function encode(token: Token): string {
  const binary = String.fromCharCode(...new TextEncoder().encode(JSON.stringify(token)));
  return btoa(binary).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
}

function decode(text: string): Token {
  try {
    const binary = atob(text.replaceAll("-", "+").replaceAll("_", "/"));
    const json = new TextDecoder().decode(Uint8Array.from(binary, (char) => char.charCodeAt(0)));
    return tokenShape.parse(JSON.parse(json));
  } catch {
    throw new ApiError(400, "invalid_token");
  }
}

/** 지금의 토큰. 표마다 가장 큰 rowid와 그 줄의 id다. */
const NOW = `SELECT strftime('%Y-%m-%dT%H:%M:%SZ', 'now') AS at, ${ANCHORED.map(
  (table) => `(SELECT json_array(rowid, ${ANCHOR_ID[table]}) FROM ${table} ORDER BY rowid DESC LIMIT 1) AS ${table}`,
).join(", ")}`;

/**
 * 토큰의 줄이 같은 id로 그대로 있는지. 그대로면 그 뒤에 더한 줄은 모두 rowid가 더 크다. SQLite는 가장 큰 rowid에 1을 더해 쓰는데,
 * 토큰의 줄이 내내 있었으니 가장 큰 rowid가 그보다 작아진 적이 없다. 줄이 없어졌으면 그 rowid를 새 줄이 다시 받을 수 있다.
 */
const kept = (table: Anchored) =>
  `(?${PARAM[table]} = 0 OR EXISTS (SELECT 1 FROM ${table} WHERE rowid = ?${PARAM[table]} AND ${ANCHOR_ID[table]} = ?${idParam(table)}))`;
/** 토큰 뒤로 줄이 더해지거나 토큰의 줄이 바뀌었는지. 통째로 주는 작은 표(태그, 폴더)에 쓴다. */
const grown = (table: "tags" | "folders") => `NOT (${kept(table)} AND NOT EXISTS (SELECT 1 FROM ${table} WHERE rowid > ?${PARAM[table]}))`;

const photoChanged = `(EXISTS (SELECT 1 FROM photo_changes WHERE rowid > ?1 AND photo_id <> '')
  OR EXISTS (SELECT 1 FROM photo_changes WHERE undone_at >= ?2))`;
const personChanged = `(EXISTS (SELECT 1 FROM person_changes WHERE rowid > ?3)
  OR EXISTS (SELECT 1 FROM person_changes WHERE undone_at >= ?2))`;
const purged = "EXISTS (SELECT 1 FROM purge_log WHERE rowid > ?4)";
/** 이름을 바꾸면 rowid가 그대로라 `grown("folders")`가 모른다. 사진 없는 기록이라 `photoChanged`에도 걸리지 않는다. */
const folderRenamed = `EXISTS (SELECT 1 FROM photo_changes WHERE rowid > ?1 AND photo_id = '' AND action = '${FOLDER_RENAME}')`;
/**
 * 폴더를 지우거나 휴지통으로 보내거나 복구했는지, 그것을 되돌렸는지, 폴더 칸을 뺐는지. 빈 폴더를 지우면 사진의 기록이 없고 줄도 그대로라
 * 다른 조건이 모른다. 다른 기기에서 지운 폴더가 목록에서 빠지려면 이것이 폴더를 다시 주게 해야 한다.
 */
const folderLogged = `(EXISTS (SELECT 1 FROM person_changes WHERE rowid > ?3 AND action IN ${FOLDER_ACTIONS})
  OR EXISTS (SELECT 1 FROM person_changes WHERE undone_at >= ?2 AND action IN ${FOLDER_ACTIONS}))`;
/**
 * 폴더와 휴지통의 폴더 칸을 통째로 다시 줄 때. 폴더의 `updated_at`, 이름, 지운 시각이 바뀌는 길을 모두 본다(`FLAGS`).
 * 폴더 칸의 사진 수는 사진의 기록(꺼내기, 되돌리기)과 완전히 지우기로 바뀌어서 같은 조건이다.
 * 버린 지 30일이 지나 칸이 빠지는 것은 기록 없이 일어나서 여기 걸리지 않는다. 앱이 칸의 `deleted_at`으로 30일을 센다.
 */
const foldersChanged = `${photoChanged} OR ${purged} OR EXISTS (SELECT 1 FROM photos WHERE rowid > ?5) OR ${grown("folders")} OR ${folderRenamed}
  OR ${folderLogged}`;

/**
 * 무엇을 다시 줄지. 사진과 기록의 줄이 그대로인지도 같은 트랜잭션에서 본다.
 * 폴더의 `updated_at`은 사진이 들고 나거나(기록이 남는다) 새 사진이 들어오거나 이름을 바꿀 때 바뀌고, 대표 사진은 완전히 지울 때 비워진다.
 * 태그는 인물 기록과 함께 바뀌고, 새 태그와 반려동물은 기록 없이 더해진다. 숨김과 다시 추천 안 함은 인물 기록과 완전히 지울 때 바뀐다.
 */
const FLAGS = `SELECT ${kept("photo_changes")} AS photo_changes, ${kept("person_changes")} AS person_changes,
  ${kept("purge_log")} AS purge_log, ${kept("photos")} AS photos,
  ${personChanged} OR ${grown("tags")} AS tags_changed,
  ${foldersChanged} AS folders_changed,
  ${personChanged} OR ${purged} AS dismissed_changed,
  ${purged} AS purged`;

/**
 * 다시 줄 사진과 하루. 되돌린 줄은 rowid가 아니라 `undone_at`으로 찾는다(인덱스가 있다). `request:` 줄은 사진이 없다(`photo_id`가 빈 글자).
 * 완전히 지운 사진은 여기 들고 `photos`에는 없다. 겹치는 id는 `IN`과 `DISTINCT`가 걸러 낸다.
 * `UNION`이나 `LIMIT`을 여기 쓰면 SQLite가 합치려고 `photos`와 `purge_log`의 id 색인을 처음부터 훑는다(1만 6천 장이면 1만 6천 행).
 * `NOT MATERIALIZED`가 없으면 SQLite가 이 줄들을 먼저 다 모아 두어서, 뒤의 `LIMIT`이 읽기를 멈추지 못한다.
 */
const TOUCHED = `WITH logged (id) AS (
    SELECT photo_id FROM photo_changes WHERE rowid > ?1 AND photo_id <> ''
    UNION ALL SELECT photo_id FROM photo_changes WHERE undone_at >= ?2),
  touched (id) AS NOT MATERIALIZED (
    SELECT id FROM logged WHERE NOT ${isDay("id")}
    UNION ALL SELECT photo_id FROM purge_log WHERE rowid > ?4
    UNION ALL SELECT id FROM photos WHERE rowid > ?5)`;

/**
 * 바뀐 사진을 한도보다 한 장 더까지만 모은다. 짧은 물음에서 한도를 본 뒤 본문을 읽기 전에 쓰기가 끼어 한도를 넘어도,
 * 본문 문장은 사진을 이만큼까지만 읽고, 답은 `too_many_changes`가 된다.
 * 넘으면 본문을 막는 조건(`whole`처럼)도 재 봤는데, 문장마다 이 목록을 따로 만들어 두고 세느라 1,000장일 때 읽은 행이 8천 행 늘었다.
 * 끼어드는 쓰기는 드물어서, 흔한 길을 가볍게 두었다.
 */
const PICKED = `picked (id) AS MATERIALIZED (SELECT DISTINCT id FROM touched LIMIT ${MAX_PHOTOS + 1})`;
const IN_PICKED = `IN (SELECT DISTINCT id FROM touched LIMIT ${MAX_PHOTOS + 1})`;

/**
 * 인물 기록에서 바뀐 얼굴과 비슷한 사진 묶음. 기록의 모양은 people.ts와 similar.ts의 머리말에 있다.
 * 되돌리면 `before_json`대로 쓰므로 앞뒤 키를 모두 모은다. 묶음은 기록에 든 묶음과, 기록에 든 사진이 지금 든 묶음이다.
 * 완전히 지우면 묶음의 대표 사진이 기록 없이 바뀌거나 묶음이 없어져서, 그때는 묶음을 모두 준다.
 */
const keysOf = (path: string, columns = ["before_json", "after_json"], part: "key" | "value" = "key") =>
  columns.map((column) => `SELECT j.${part} FROM changed c, json_each(c.${column}, '$.${path}') j`).join(" UNION ALL ");
const PERSON = `WITH changed (before_json, after_json) AS (
    SELECT before_json, after_json FROM person_changes WHERE rowid > ?3
    UNION ALL SELECT before_json, after_json FROM person_changes WHERE undone_at >= ?2),
  face_ids (id) AS NOT MATERIALIZED (${keysOf("faces")} UNION ALL ${keysOf("filled", ["after_json"], "value")}),
  member_keys (id) AS (${keysOf("similar_members")}),
  group_ids (id) AS (${keysOf("similar_groups")}
    UNION ALL SELECT group_id FROM similar_members WHERE photo_id IN (SELECT id FROM member_keys)
    UNION ALL SELECT id FROM similar_groups WHERE ${purged})`;
/** 바뀐 얼굴도 사진처럼 한도 한 개 위까지만 모은다. */
const PICKED_FACES = `picked_faces (id) AS MATERIALIZED (SELECT DISTINCT id FROM face_ids LIMIT ${MAX_FACES + 1})`;

/** 짧은 물음에서 본문을 읽기 전에 세는 바뀐 사진과 얼굴의 수. 한도에서 하나 위까지만 센다. */
const PHOTO_COUNT = `${TOUCHED}, ${PICKED} SELECT count(*) AS n FROM picked`;
const FACE_COUNT = `${PERSON}, ${PICKED_FACES} SELECT count(*) AS n FROM picked_faces`;

/**
 * 조건이 참일 때만 표 전체를 읽는다. 조건만 `WHERE`에 두면 SQLite가 거짓이어도 표를 끝까지 훑는다.
 * 한 줄짜리 `go`를 앞에 두고 `CROSS JOIN`으로 순서를 묶어, 거짓이면 표를 열지 않는다.
 */
const whole = (table: string, when: string, where = "TRUE") =>
  `WITH go AS (SELECT 1 WHERE ${when}) SELECT ${table}.* FROM go CROSS JOIN ${table} WHERE ${where} ORDER BY ${table}.rowid`;

type Row = Record<string, string | number | null>;
type Flags = Record<"photo_changes" | "person_changes" | "purge_log" | "photos" | `${"tags" | "folders" | "dismissed"}_changed` | "purged", 0 | 1>;

/** 바뀐 것이 없을 때의 답. */
const UNCHANGED = {
  photos: [],
  removed_photo_ids: [],
  days: [],
  photo_tags: [],
  memos: [],
  links: [],
  faces: [],
  similar: null,
  tags: null,
  folders: null,
  trashed_folders: null,
  dismissed_suggestions: null,
};

/** 토큰으로 이어 받을 수 없는 까닭. */
function brokenBy(flags: Flags): string | null {
  // DB를 다시 넣었거나 기록이 바뀌었다. 토큰 뒤에 무엇이 바뀌었는지 알 수 없다.
  if (!flags.photo_changes || !flags.person_changes || !flags.purge_log) return "history_replaced";
  // 가장 나중에 들어온 사진을 완전히 지웠다. 그 rowid를 새 사진이 다시 받았을 수 있어 새 사진을 가려낼 수 없다.
  if (!flags.photos) return "photo_rowid_reused";
  return null;
}

/**
 * 먼저 바뀐 것이 있는지와 바뀐 사진, 얼굴의 수만 본다(D1 읽은 행 30행 안쪽). 없으면 그 시점의 토큰을 주고 끝내고,
 * 한도를 넘으면 본문을 읽지 않고 전체 받기를 알린다. 넘지 않으면 토큰과 바뀐 것을 한 번의 `db.batch`(한 트랜잭션)로 다시 읽는다.
 * 목록끼리, 그리고 토큰과 목록의 시점이 어긋나지 않는다.
 * `rows_read`는 시험이 읽은 행을 재는 데 쓴다. `beforeBody`는 짧은 물음과 본문 사이에 쓰기를 끼우는 시험에만 쓴다.
 */
export async function readSync(db: D1Database, since: string | undefined, beforeBody?: () => Promise<unknown>) {
  if (since === undefined) {
    const { results, meta } = await db.prepare(NOW).all<Row>();
    return { body: { token: tokenOf(results[0]!) }, rows_read: meta.rows_read };
  }
  const token = decode(since);
  const params: (string | number | null)[] = [
    token.photo_changes[0],
    toUtcSeconds(Date.parse(token.at) - UNDO_LAG_SECONDS * 1000),
    token.person_changes[0],
    token.purge_log[0],
    token.photos[0],
    token.tags[0],
    token.folders[0],
    ...ANCHORED.map((table) => token[table][1]),
  ];
  const read = (sql: string) => bindUsed(db, sql, params);
  const sumRows = (results: D1Result[]) => results.reduce((sum, result) => sum + result.meta.rows_read, 0);

  const probe = await db.batch<Row>([db.prepare(NOW), read(FLAGS), read(PHOTO_COUNT), read(FACE_COUNT)]);
  let rows_read = sumRows(probe);
  const probeToken = tokenOf(probe[0]!.results[0]!);
  const probed = probe[1]!.results[0] as unknown as Flags;
  const probeBroken = brokenBy(probed);
  if (probeBroken !== null) return { body: { full_required: probeBroken, token: probeToken }, rows_read };
  // 바뀐 것을 읽어 보고 한도를 넘었다고 하면 전체 받기보다 많이 읽는다(1만 6천 장을 올린 뒤면 약 29만 행).
  const overLimit = (photos: number, faces: number) => photos > MAX_PHOTOS || faces > MAX_FACES;
  if (overLimit(probe[2]!.results[0]!.n as number, probe[3]!.results[0]!.n as number)) {
    return { body: { full_required: "too_many_changes", token: probeToken }, rows_read };
  }
  // 폴더는 사진의 기록, 이름 바꾸기, 폴더 지우기, 완전히 지우기, 새 사진과 함께 바뀌고, 태그는 인물 기록과 함께 바뀐다. 둘 다 아니면 바뀐 것이 없다.
  if (!probed.tags_changed && !probed.folders_changed) return { body: { token: probeToken, ...UNCHANGED }, rows_read };
  await beforeBody?.();

  const loggedDays = `SELECT substr(id, ${DAY.length + 1}) AS day FROM logged WHERE ${isDay("id")}`;
  const results = await db.batch<Row>([
    db.prepare(NOW),
    read(FLAGS),
    read(`${TOUCHED}, ${PICKED} SELECT id FROM picked`),
    read(`${TOUCHED} SELECT DISTINCT day FROM (${loggedDays})`),
    read(`${TOUCHED} SELECT ${LIST_COLUMNS} FROM photos WHERE id ${IN_PICKED}`),
    read(`${TOUCHED} SELECT * FROM photo_tags WHERE photo_id ${IN_PICKED} ORDER BY rowid`),
    read(`${TOUCHED} SELECT * FROM (SELECT rowid AS r, * FROM memos WHERE target_kind = 'photo' AND target_id ${IN_PICKED}
      UNION ALL SELECT rowid, * FROM memos WHERE target_kind = 'day' AND target_id IN (${loggedDays})) ORDER BY r`),
    read(`${TOUCHED} SELECT * FROM links WHERE photo_id ${IN_PICKED} ORDER BY rowid`),
    read(`${PERSON} SELECT id, photo_id, tag_id, bbox, ${HAS_EMBEDDING} AS has_embedding
      FROM faces WHERE id IN (SELECT DISTINCT id FROM face_ids LIMIT ${MAX_FACES + 1}) ORDER BY rowid`),
    read(`${PERSON}, ${PICKED_FACES} SELECT (SELECT count(*) FROM picked_faces) AS face_count,
      (SELECT json_group_array(DISTINCT id) FROM group_ids) AS group_ids,
      (SELECT json_group_array(DISTINCT id) FROM member_keys) AS photo_ids`),
    read(`${PERSON} SELECT * FROM similar_groups WHERE id IN (SELECT id FROM group_ids) ORDER BY rowid`),
    read(`${PERSON} SELECT * FROM similar_members
      WHERE group_id IN (SELECT id FROM group_ids) OR photo_id IN (SELECT id FROM member_keys) ORDER BY rowid`),
    read(whole("tags", `${personChanged} OR ${grown("tags")}`)),
    read(whole("folders", foldersChanged, LIVE_FOLDER)),
    read(`WITH go AS (SELECT 1 WHERE ${foldersChanged}) SELECT t.* FROM go CROSS JOIN (${TRASHED_FOLDERS}) t ORDER BY t.deleted_at DESC, t.id`),
    read(whole("dismissed_suggestions", `${personChanged} OR ${purged}`, `${HIDDEN_LISTED} OR ${CLEANUP_LISTED}`)),
  ]);
  rows_read += sumRows(results);
  const [now, flagRow, touchedRows, dayRows, photoRows, photoTags, memos, links, faceRows, personKeys, groupRows, memberRows, tags, folders, trashed, dismissed] =
    results.map((result) => result.results);
  const next = tokenOf(now![0]!);
  const flags = flagRow![0] as unknown as Flags;
  const keys = personKeys![0] as { face_count: number; group_ids: string; photo_ids: string };

  const fullRequired = (reason: string) => ({ body: { full_required: reason, token: next }, rows_read });
  const broken = brokenBy(flags);
  if (broken !== null) return fullRequired(broken);
  // 짧은 물음과 본문 사이에 쓰기가 끼어 한도를 넘었다. 본문 문장은 한도 한 장 위까지만 읽었다.
  if (overLimit(touchedRows!.length, keys.face_count)) return fullRequired("too_many_changes");

  const photos = (photoRows as PhotoRow[]).map(toPhoto);
  const present = new Set(photos.map(({ id }) => id));
  const groupIds = JSON.parse(keys.group_ids) as string[];
  const memberPhotoIds = JSON.parse(keys.photo_ids) as string[];
  return {
    body: {
      token: next,
      photos,
      removed_photo_ids: touchedRows!.map(({ id }) => id as string).filter((id) => !present.has(id)).sort(),
      days: dayRows!.map(({ day }) => day as string).sort(),
      photo_tags: photoTags,
      memos: memos!.map(({ r: _, ...memo }) => memo),
      links,
      faces: faceRows!.map(toListedFace),
      similar:
        groupIds.length === 0 && memberPhotoIds.length === 0 && !flags.purged
          ? null
          : {
              full: flags.purged === 1,
              group_ids: groupIds.sort(),
              photo_ids: memberPhotoIds.sort(),
              groups: groupRows!.map((group) => ({ ...group, stacked: group.stacked === 1 })),
              members: memberRows!.map((member) => ({ ...member, keep: member.keep === 1 })),
            },
      tags: flags.tags_changed ? tags : null,
      folders: flags.folders_changed ? (folders as FolderRow[]).map(toFolder) : null,
      /** 휴지통의 폴더 칸(`GET /folders/trash`). 폴더와 같이 바뀌어서 같이 준다. */
      trashed_folders: flags.folders_changed ? trashed : null,
      dismissed_suggestions: flags.dismissed_changed ? dismissed : null,
    },
    rows_read,
  };
}

function tokenOf(now: Row): string {
  const anchors = Object.fromEntries(
    ANCHORED.map((table) => [table, now[table] === null ? [0, null] : (JSON.parse(now[table] as string) as [number, string])]),
  ) as Record<Anchored, [number, string | null]>;
  return encode({ v: 1, at: now.at as string, ...anchors });
}

/**
 * 토큰 뒤에 바뀐 것. `since`가 없으면 지금의 토큰만 준다. 앱은 전체 받기를 시작하기 **전에** 토큰을 받아 둬야 빈틈이 없다(docs/CACHING.md 5-2).
 * 토큰으로 이어 받을 수 없으면 200에 `full_required`(이유)와 지금의 토큰을 준다. 이 토큰을 들고 전체를 받으면 된다.
 */
export const sync = new Hono<AppEnv>().get("/sync", async (c) => c.json((await readSync(c.env.DB, c.req.query("since"))).body));

import { Hono } from "hono";
import { z } from "zod";
import { allChangeable, changeAttached, changeRequest, readAttached } from "../changes.ts";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { CREATABLE_KINDS, linked, personOnce, personWrites, retrying, UNUSED_ID } from "../people.ts";
import { MAX_PHOTOS, nowUtc, parseBody, unique } from "../validate.ts";

type Tag = { id: string; kind: string; name: string; status: string; created_at: string | null };

/** 임시 태그가 남으려면 만든 뒤 이 기간 안에 `KEEPING_PHOTO_COUNT`장 이상 써야 한다. docs/PLAN.md 태그 규칙 5번. */
const TRIAL_SECONDS = 30 * 24 * 60 * 60;
const KEEPING_PHOTO_COUNT = 5;

/**
 * 정리 화면에서 지울지 물을 태그인지. 앱의 `Tag.needsCleanup`(ios/Chaenpics/Data/Tag.swift)과 같은 규칙이다.
 * - 직접 만드는 종류이고 아직 임시다. 사람과 반려동물은 대상이 아니다
 * - 만든 날이 있다. 칸을 더하기 전부터 있던 태그는 언제 만들었는지 몰라서 묻지 않는다
 * - 만든 지 30일이 **넘었다**. 정확히 30일이면 아직이다. UTC 초로 바꿔 빼므로 시간대 표기와 상관없다
 * - 붙은 사진이 5장 미만이다. 휴지통에 있는 사진도 센다. 지우면 그 사진에서도 떨어지기 때문이다
 *
 * `tag`는 tags의 별칭, `now`는 지금 시각을 넣을 자리다.
 */
export const needsCleanup = (tag: string, now: string) => `(${tag}.kind IN ${CREATABLE_KINDS} AND ${tag}.status = 'temporary'
  AND ifnull(unixepoch(${now}) - unixepoch(${tag}.created_at) > ${TRIAL_SECONDS}, 0)
  AND (SELECT count(*) FROM photo_tags WHERE tag_id = ${tag}.id) < ${KEEPING_PHOTO_COUNT})`;

/** 사용자가 확인할 때 본 사진(`seen ->> 'photo_ids'`)과 지금 태그가 붙은 사진이 다른지. */
const photosChanged = (seen: string, tagId: string) => `(
  (SELECT count(*) FROM photo_tags WHERE tag_id = ${tagId}) <> json_array_length(${seen}, '$.photo_ids')
  OR EXISTS (SELECT 1 FROM photo_tags p WHERE p.tag_id = ${tagId}
    AND p.photo_id NOT IN (SELECT value FROM json_each(${seen}, '$.photo_ids'))))`;

/** 변경 기록에 남기는 태그의 값. 되살릴 때 이 값으로 다시 만든다(people.ts의 `personWrites`). */
const tagValue = (t: string, status = `${t}.status`) =>
  `json_object('kind', ${t}.kind, 'name', ${t}.name, 'status', ${status}, 'created_at', ${t}.created_at)`;

const ids = z.array(z.string()).min(1).max(MAX_PHOTOS).refine(unique, "같은 id가 두 번 들어 있다");

const keepBody = z.strictObject({ tag_ids: ids });
const removeBody = z.strictObject({
  /** 다시 보내도 또 지우지 않으려면 앱이 정한 id가 있어야 한다. */
  change_id: z.uuid().toLowerCase(),
  /** 사용자가 확인한 태그와 그때 그 태그가 붙어 있던 사진. 휴지통에 있는 사진도 넣는다. */
  tags: z
    .array(z.strictObject({ id: z.string(), photo_ids: z.array(z.string()).max(MAX_PHOTOS).refine(unique, "같은 사진이 두 번 들어 있다") }))
    .min(1)
    .max(MAX_PHOTOS)
    .refine((tags) => unique(tags.map(({ id }) => id)), "같은 태그가 두 번 들어 있다"),
  confirmed_count: z.int().optional(),
});

type Problem = { id: string; problem: "missing" | "person" | "changed" | "not_target" };

/** 하나라도 있으면 아무것도 바꾸지 않는다. 사용자가 본 것과 다른 태그가 사라지거나 고정되면 안 된다. */
function rejectProblems(problems: Problem[]) {
  const having = (problem: Problem["problem"]) =>
    problems
      .filter((row) => row.problem === problem)
      .map(({ id }) => id)
      .sort();
  if (having("missing").length > 0) throw new ApiError(404, "tag_not_found", { tag_ids: having("missing") });
  if (having("person").length > 0) {
    throw new ApiError(400, "invalid_body", { issues: [{ path: "tags", message: "사람과 반려동물은 정리 대상이 아니다" }] });
  }
  if (having("changed").length > 0) throw new ApiError(409, "tags_changed", { tag_ids: having("changed") });
  if (having("not_target").length > 0) throw new ApiError(409, "not_cleanup_target", { tag_ids: having("not_target") });
}

/** 지운 결과. 처음 응답과 다시 보낸 요청의 응답이 같은 모양이다. `tags`는 지우기 전의 값이다. */
async function removal(db: D1Database, changeId: string) {
  type Found = { before_json: string; undone_at: string | null; photo_ids: string };
  const found = (await db
    .prepare(
      `SELECT before_json, undone_at, (SELECT json_group_array(photo_id) FROM photo_changes WHERE change_id = ?1) AS photo_ids
       FROM person_changes WHERE change_id = ?1`,
    )
    .bind(changeId)
    .first<Found>())!;
  const before = JSON.parse(found.before_json) as { tags: Record<string, Omit<Tag, "id">> };
  const photoIds = (JSON.parse(found.photo_ids) as string[]).sort();
  return {
    change_id: changeId,
    /** 태그가 떨어진 사진의 수. 되돌릴 때 이 장 수를 확인받는다. */
    changed_count: photoIds.length,
    tags: Object.entries(before.tags).map(([id, tag]) => ({ id, ...tag })),
    photo_ids: photoIds,
    photo_tags: await readAttached(db, "photo_tags", photoIds),
    undone: found.undone_at !== null,
  };
}

/**
 * 정리 화면의 임시 태그. 화면이 거른 조건을 서버도 쓰는 순간에 다시 본다.
 * 기록은 인물 탭과 같은 `person_changes`에 남는다. 그래서 `revision`이 바뀌고, 지운 것은 `POST /changes/:id/undo`로 되돌린다.
 */
export const temporaryTags = new Hono<AppEnv>()
  /**
   * 임시 태그를 고정 태그로 바꾼다. 다시 묻지 않는다. 이미 고정인 태그는 건너뛰고 지금 값을 준다.
   * 지울지 물을 태그가 아닌 임시 태그가 하나라도 섞이면 아무것도 바꾸지 않는다. 확인과 쓰기가 한 트랜잭션이다.
   * 되돌리지 않는다. 기록은 `revision`을 바꾸려고만 남긴다.
   */
  .post("/temporary-tags/keep", async (c) => {
    const db = c.env.DB;
    const { tag_ids } = await parseBody(c.req.raw, keepBody);
    const changeId = crypto.randomUUID();
    const now = nowUtc();
    const problems = `SELECT value AS id, CASE WHEN t.id IS NULL THEN 'missing' WHEN t.kind NOT IN ${CREATABLE_KINDS} THEN 'person'
        WHEN t.status = 'temporary' AND NOT ${needsCleanup("t", "?2")} THEN 'not_target' END AS problem
      FROM json_each(?1) LEFT JOIN tags t ON t.id = value WHERE problem IS NOT NULL`;
    const [found, , , tags] = await db.batch([
      db.prepare(problems).bind(JSON.stringify(tag_ids), now),
      db
        .prepare(
          `INSERT INTO person_changes (change_id, action, before_json, after_json, changed_at)
           SELECT ?3, 'keep', json_object('tags', json(before)), json_object('tags', json(after)), ?2
           FROM (
             SELECT count(*) AS n, json_group_object(t.id, ${tagValue("t")}) AS before,
               json_group_object(t.id, ${tagValue("t", "'fixed'")}) AS after
             FROM tags t WHERE t.id IN (SELECT value FROM json_each(?1)) AND t.status = 'temporary')
           WHERE n > 0 AND NOT EXISTS (${problems})`,
        )
        .bind(JSON.stringify(tag_ids), now, changeId),
      ...personWrites("after_json").first.map((sql) => db.prepare(sql).bind(changeId)),
      db.prepare("SELECT * FROM tags WHERE id IN (SELECT value FROM json_each(?)) ORDER BY rowid").bind(JSON.stringify(tag_ids)),
    ]);
    rejectProblems(found!.results as Problem[]);
    return c.json({ tags: tags!.results });
  })
  /**
   * 임시 태그를 없애고, 붙어 있던 사진 모두(휴지통에 있는 사진 포함)에서 뗀다. 사진은 그대로다.
   * 사용자가 본 사진과 지금 붙은 사진이 다르거나, 지울지 물을 태그가 아닌 것이 하나라도 섞이면 아무것도 지우지 않는다.
   * 장 수는 태그가 붙은 사진을 한 번씩 센 수이고, 0장이어도 보낸다.
   */
  .post("/temporary-tags/remove", async (c) => {
    const db = c.env.DB;
    const body = await parseBody(c.req.raw, removeBody);
    const request = await changeRequest(c.req, body.change_id, { ...body, change_id: undefined });
    const seen = JSON.stringify(body.tags);
    const tagIds = body.tags.map(({ id }) => id);

    const plan = async () => {
      const { results } = await db
        .prepare(
          `SELECT s.value ->> 'id' AS id, CASE WHEN t.id IS NULL THEN 'missing' WHEN t.kind NOT IN ${CREATABLE_KINDS} THEN 'person'
             WHEN ${photosChanged("s.value", "t.id")} THEN 'changed' WHEN NOT ${needsCleanup("t", "?2")} THEN 'not_target' END AS problem
           FROM json_each(?1) s LEFT JOIN tags t ON t.id = s.value ->> 'id' WHERE problem IS NOT NULL`,
        )
        .bind(seen, nowUtc())
        .all<Problem>();
      rejectProblems(results);
      const photoIds = [...new Set(body.tags.flatMap(({ photo_ids }) => photo_ids))].sort();
      if (body.confirmed_count !== photoIds.length) throw new ApiError(409, "confirmation_required", { target_count: photoIds.length });
      return photoIds;
    };

    // 확인한 것이 쓰는 순간에도 그대로일 때만 기록한다. 기록이 없으면 사진에서 떼지도, 태그를 없애지도 않는다.
    const record = (photoIds: string) => (changeId: string, now: string) =>
      db
        .prepare(
          `INSERT INTO person_changes (change_id, action, before_json, after_json, changed_at)
           SELECT ?1, 'remove_tags',
             json_object('tags', json((SELECT json_group_object(t.id, ${tagValue("t")}) FROM tags t
               WHERE t.id IN (SELECT value ->> 'id' FROM json_each(?4))))),
             json_object('tags', json((SELECT json_group_object(value ->> 'id', NULL) FROM json_each(?4)))), ?2
           WHERE NOT EXISTS (SELECT 1 FROM json_each(?4) s LEFT JOIN tags t ON t.id = s.value ->> 'id'
               WHERE t.id IS NULL OR NOT ${needsCleanup("t", "?2")} OR ${photosChanged("s.value", "t.id")})
             AND ${allChangeable("?3")} AND ${UNUSED_ID}`,
        )
        .bind(changeId, now, photoIds, seen);

    return c.json(
      await personOnce(
        db,
        request,
        () =>
          retrying(db, request.id, async () => {
            const photoIds = await plan();
            // 사진에서 뗀 뒤 `personWrites`의 마지막 문장이 아무 데도 쓰지 않는 기록 속 태그를 없앤다.
            await changeAttached(db, "photo_tags", {
              photoIds,
              after: Object.fromEntries(tagIds.map((id) => [id, null])),
              confirmedCount: body.confirmed_count,
              request,
              linked: linked(record(JSON.stringify(photoIds)), db),
            });
          }),
        removal,
      ),
    );
  });

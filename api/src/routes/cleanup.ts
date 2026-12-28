import { Hono } from "hono";
import { z } from "zod";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { readPage } from "../page.ts";
import { personWrites } from "../people.ts";
import { nowUtc, parseBody } from "../validate.ts";

/**
 * 정리 화면의 분류. 앱의 `CleanupKind`(ios/Chaenpics/Data/DismissedCleanupItem.swift)와 같다.
 * 인물 탭에서 숨긴 것(`hidden_person`, `hidden_face`)도 같은 표에 있지만 여기서는 읽지도 바꾸지도 않는다.
 * `blurry`(흐린 사진, 대상은 사진 id)는 앱보다 먼저 더했고 지금은 앱도 쓴다(#17). 앱은 모르는 종류의 줄을 건너뛰고 나머지를 읽는다.
 */
const CLEANUP_KINDS = ["large_video", "similar_group", "screenshot", "blog_waiting", "blurry"] as const;

const target = z.strictObject({ kind: z.enum(CLEANUP_KINDS), target_id: z.string().min(1) });

/** 가리키는 것이 있는지. 묶음은 묶음의 id, 나머지는 사진의 id다. 휴지통에 있는 사진도 있다고 본다. */
const targetExists = (kind: string, id: string) => `iif(${kind} = 'similar_group',
  EXISTS (SELECT 1 FROM similar_groups WHERE id = ${id}), EXISTS (SELECT 1 FROM photos WHERE id = ${id}))`;

/** `GET /cleanup/dismissed`가 주는 줄. `GET /sync`도 같은 줄을 준다. */
export const CLEANUP_LISTED = `kind IN ('${CLEANUP_KINDS.join("', '")}') AND ${targetExists("kind", "target_id")}`;

const SAVED = "SELECT * FROM dismissed_suggestions WHERE kind = ?1 AND target_id = ?2";

/**
 * 하나를 다시 추천 안 함으로 하거나(true) 되돌린다. 이미 그 상태면 아무것도 쓰지 않아 처음 시각이 남는다.
 * 기록은 인물 탭의 숨기기와 같은 `person_changes`에 남기고 같은 문장(`personWrites`)으로 쓴다. 그래서 `revision`이 바뀌고,
 * 표에서 줄을 없애는 SQL이 people.ts 한 곳에 남는다(test/safety.test.ts). 되돌리지는 않는다. 앱은 반대 요청을 보낸다.
 * 확인과 쓰기가 한 트랜잭션이라, 그사이에 휴지통 비우기가 사진을 지웠으면 쓰지 않고 404다.
 */
async function setDismissed(db: D1Database, kind: string, targetId: string, dismissed: boolean) {
  const changeId = crypto.randomUUID();
  const results = await db.batch<Record<string, unknown>>([
    db.prepare(`SELECT ${targetExists("?1", "?2")} AS found`).bind(kind, targetId),
    db
      .prepare(
        `INSERT INTO person_changes (change_id, action, before_json, after_json, changed_at)
         SELECT ?3, iif(?4, 'dismiss', 'undismiss'),
           json_object('dismissed_suggestions', json_object(?1, json_object(?2,
             json(ifnull((SELECT json_object('dismissed_at', dismissed_at) FROM (${SAVED})), 'null'))))),
           json_object('dismissed_suggestions', json_object(?1, json_object(?2,
             json(iif(?4, json_object('dismissed_at', ?5), 'null'))))),
           ?5
         WHERE ${targetExists("?1", "?2")} AND EXISTS (${SAVED}) <> ?4`,
      )
      .bind(kind, targetId, changeId, dismissed ? 1 : 0, nowUtc()),
    ...personWrites("after_json").last.map((sql) => db.prepare(sql).bind(changeId)),
    db.prepare(SAVED).bind(kind, targetId),
  ]);
  if (results[0]!.results[0]!.found === 0) {
    throw kind === "similar_group"
      ? new ApiError(404, "similar_group_not_found", { group_ids: [targetId] })
      : new ApiError(404, "photo_not_found", { photo_ids: [targetId] });
  }
  return { dismissed_suggestion: results.at(-1)!.results[0] ?? null };
}

/** 정리 화면에서 다시 추천 안 하기로 한 것. 분류마다 따로 남아서, 한 분류에서 뺀 사진도 다른 분류에는 나온다. */
export const cleanup = new Hono<AppEnv>()
  /**
   * 가리키는 사진이나 묶음이 없어진 줄은 주지 않는다. 휴지통 비우기가 함께 지우지만(jobs/purgeTrash.ts), 남은 줄이 있어도 앱이 모르는 id를 받지 않게 한다.
   * 휴지통에 있는 사진의 줄은 준다. 빼면 복구한 사진이 다시 추천된다.
   */
  .get("/cleanup/dismissed", async (c) =>
    c.json(
      await readPage(c.env.DB, c.req.query("cursor"), {
        from: "dismissed_suggestions",
        name: "cleanup_dismissed",
        where: CLEANUP_LISTED,
      }),
    ),
  )
  .post("/cleanup/dismissed", async (c) => {
    const { kind, target_id } = await parseBody(c.req.raw, target);
    return c.json(await setDismissed(c.env.DB, kind, target_id, true));
  })
  .post("/cleanup/dismissed/remove", async (c) => {
    const { kind, target_id } = await parseBody(c.req.raw, target);
    return c.json(await setDismissed(c.env.DB, kind, target_id, false));
  });

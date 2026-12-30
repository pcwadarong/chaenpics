import { Hono } from "hono";
import { z } from "zod";
import { allChangeable, changeAttached, changeRequest, type ChangeRequest, type Linked } from "../changes.ts";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { personOnce, retrying, UNUSED_ID } from "../people.ts";
import { findPhotos } from "../photo.ts";
import {
  bindUsed,
  DETACH_PHOTOS,
  FIX_GROUPS,
  type Keys,
  RECORD_AFTER,
  RECORDED,
  recordUserChange,
  replaceAutoGroups,
  type USER_ACTIONS,
} from "../similar.ts";
import { MAX_PHOTOS, parseBody, photoIds, unique } from "../validate.ts";

type Row = Record<string, string | number | null>;

/** 다시 보내도 또 바꾸지 않으려면 앱이 정한 id가 있어야 한다(routes/people.ts와 같다). */
const requiredChangeId = z.uuid().toLowerCase();
const photoId = z.string().min(1);

/** 폰이 계산한 묶음. 사진마다 대표(남길 사진)와의 거리와 남길 사진인지를 준다. 남길 사진은 묶음마다 하나다. */
const autoGroup = z.strictObject({
  members: z
    .array(z.strictObject({ photo_id: photoId, distance: z.number().min(0), keep: z.boolean() }))
    .min(2)
    .max(MAX_PHOTOS)
    .refine((members) => members.filter(({ keep }) => keep).length === 1, "남길 사진이 하나여야 한다"),
});
const autoBody = z
  .strictObject({ change_id: requiredChangeId, photo_ids: photoIds, groups: z.array(autoGroup).max(MAX_PHOTOS) })
  .superRefine(({ photo_ids, groups }, context) => {
    const grouped = groups.flatMap(({ members }) => members.map(({ photo_id }) => photo_id));
    if (!unique(grouped)) context.addIssue({ code: "custom", path: ["groups"], message: "한 사진이 두 묶음에 들어 있다" });
    const computed = new Set(photo_ids);
    if (grouped.some((id) => !computed.has(id))) {
      context.addIssue({ code: "custom", path: ["groups"], message: "photo_ids에 없는 사진이 들어 있다" });
    }
  });
const editBody = z
  .strictObject({ change_id: requiredChangeId, stacked: z.boolean().optional(), cover_photo_id: photoId.optional() })
  .refine(({ stacked, cover_photo_id }) => stacked !== undefined || cover_photo_id !== undefined, "바꿀 값이 없다");
const manualBody = z
  .strictObject({ change_id: requiredChangeId, photo_ids: photoIds.min(2), cover_photo_id: photoId })
  .refine(({ photo_ids, cover_photo_id }) => photo_ids.includes(cover_photo_id), "대표 사진이 photo_ids에 없다");
const removeBody = z.strictObject({ change_id: requiredChangeId, photo_id: photoId });

/**
 * 묶음을 바꾼 결과. 처음 응답과 다시 보낸 요청의 응답이 같은 모양이고, 묶음과 구성원은 지금 값이다.
 * `similar_groups`, `similar_members`는 이 변경이 다룬 묶음 중 남아 있는 것과 그 구성원 전부다. `removed_group_ids`는 없어진 묶음이다.
 * 앱은 이 묶음들의 행을 통째로 바꿔 끼우면 된다.
 */
async function describe(db: D1Database, changeId: string) {
  const found = (await db
    .prepare("SELECT action, before_json, after_json, undone_at FROM person_changes WHERE change_id = ?")
    .bind(changeId)
    .first<{ action: string; before_json: string; after_json: string; undone_at: string | null }>())!;
  type Record = { similar_groups: { [id: string]: object | null }; group_id?: string; skipped?: string[] };
  const before = JSON.parse(found.before_json) as Record;
  const after = JSON.parse(found.after_json) as Record;
  const ids = [...new Set([...Object.keys(before.similar_groups), ...Object.keys(after.similar_groups)])].sort();
  const [groups, members] = await db.batch<Row>([
    db.prepare("SELECT * FROM similar_groups WHERE id IN (SELECT value FROM json_each(?)) ORDER BY rowid").bind(JSON.stringify(ids)),
    db.prepare("SELECT * FROM similar_members WHERE group_id IN (SELECT value FROM json_each(?)) ORDER BY rowid").bind(JSON.stringify(ids)),
  ]);
  const left = new Set(groups!.results.map(({ id }) => id));
  return {
    change_id: changeId,
    ...(after.group_id === undefined ? {} : { group_id: after.group_id }),
    similar_groups: groups!.results.map((group) => ({ ...group, stacked: group.stacked === 1 })),
    similar_members: members!.results.map((member) => ({ ...member, keep: member.keep === 1 })),
    // 있다가 없어진 묶음만. 이번에 만들었다가 한 장만 남아 바로 없앤 묶음은 앱이 모르는 id라 알리지 않는다.
    removed_group_ids: ids.filter((id) => before.similar_groups[id] != null && !left.has(id)),
    ...(after.skipped === undefined ? {} : { skipped_photo_ids: after.skipped.sort() }),
    undone: found.undone_at !== null,
  };
}

async function findGroup(db: D1Database, id: string) {
  const group = await db.prepare("SELECT * FROM similar_groups WHERE id = ?").bind(id).first<Row>();
  if (group === null) throw new ApiError(404, "similar_group_not_found", { group_ids: [id] });
  return group;
}

/** 사진의 묶음. 한 사진은 한 묶음에만 있다. */
async function memberships(db: D1Database, photoIds: string[]) {
  const { results } = await db
    .prepare("SELECT photo_id, group_id FROM similar_members WHERE photo_id IN (SELECT value FROM json_each(?))")
    .bind(JSON.stringify(photoIds))
    .all<{ photo_id: string; group_id: string }>();
  return new Map(results.map(({ photo_id, group_id }) => [photo_id, group_id]));
}

/** 이 묶음과 사진에 닿는 묶음과 사진을 모두 모은다. 되돌릴 때 이 행만 지우고 다시 쓴다(similar.ts의 `closed`). */
async function closure(db: D1Database, groups: string[], photos: string[]): Promise<Keys> {
  const keys = { groups: new Set(groups), photos: new Set(photos) };
  for (;;) {
    const size = keys.groups.size + keys.photos.size;
    const { results } = await db
      .prepare(
        `SELECT group_id, photo_id FROM similar_members
         WHERE group_id IN (SELECT value FROM json_each(?1)) OR photo_id IN (SELECT value FROM json_each(?2))`,
      )
      .bind(JSON.stringify([...keys.groups]), JSON.stringify([...keys.photos]))
      .all<{ group_id: string; photo_id: string }>();
    for (const { group_id, photo_id } of results) {
      keys.groups.add(group_id);
      keys.photos.add(photo_id);
    }
    if (keys.groups.size + keys.photos.size === size) return { groups: [...keys.groups].sort(), photos: [...keys.photos].sort() };
  }
}

async function refuseTrashed(db: D1Database, ids: string[]) {
  const photos = await findPhotos(db, ids, "id, deleted_at");
  const trashed = photos.filter(({ deleted_at }) => deleted_at !== null).map(({ id }) => id as string);
  if (trashed.length > 0) throw new ApiError(409, "photo_trashed", { photo_ids: trashed.sort() });
}

type UserChange = {
  action: (typeof USER_ACTIONS)[number];
  keys: Keys;
  /** 쓰는 순간에도 맞아야 하는 조건. `?5`(요청의 사진)와 `?6`부터 들어가는 `params`를 쓴다. */
  valid: string;
  params: (string | null)[];
  /** 기록을 남긴 뒤 쓰는 문장. `?1`이 change_id다. */
  writes: (db: D1Database, changeId: string) => D1PreparedStatement[];
  /** 기록에 더 남길 값. */
  extra?: Record<string, string>;
};

/**
 * 사용자가 묶음을 바꾼다. 사진의 값을 바꾸지 않아 장 수를 확인받지 않는다(AGENTS.md 0-6의 예외). 앱은 되돌리기 알림을 띄운다.
 * `POST /faces`처럼 `changeAttached`를 거쳐 사진이 있는지를 쓰는 순간에 한 번 더 보고, 다시 보낸 요청을 알아볼 기록(`request:`)을 남긴다.
 * 읽은 뒤 쓰기 전에 묶음이 바뀌었으면 기록이 남지 않고 `retrying`이 다시 읽어서 한다.
 */
async function changeGroups(
  db: D1Database,
  request: ChangeRequest,
  requestPhotos: string[],
  prepare: () => Promise<UserChange>,
) {
  return personOnce(
    db,
    request,
    () =>
      retrying(db, request.id, async () => {
        const change = await prepare();
        const record = (changeId: string, now: string) =>
          bindUsed(db, recordUserChange(`${allChangeable("?5")} AND ${UNUSED_ID}`, change.valid), [
            changeId,
            JSON.stringify(change.keys),
            change.action,
            now,
            JSON.stringify(requestPhotos),
            ...change.params,
          ]);
        const extra = (changeId: string) =>
          Object.entries(change.extra ?? {}).map(([key, value]) =>
            db.prepare(`UPDATE person_changes SET after_json = json_set(after_json, '$.${key}', ?2) WHERE change_id = ?1`).bind(changeId, value),
          );
        const writes: Linked = {
          first: (changeId, now) => [
            record(changeId, now),
            ...change.writes(db, changeId),
            ...FIX_GROUPS.map((sql) => db.prepare(sql).bind(changeId)),
            db.prepare(RECORD_AFTER).bind(changeId),
            ...extra(changeId),
          ],
          guard: RECORDED,
          last: () => [],
        };
        await changeAttached(db, "photo_tags", {
          photoIds: requestPhotos,
          after: {},
          confirmedCount: requestPhotos.length,
          request,
          linked: writes,
        });
      }),
    describe,
  );
}

/**
 * 비슷한 사진 묶음을 쓴다. 읽기(`GET /similar-groups`, `/similar-members`)는 routes/library.ts에 있다.
 * 기록은 `person_changes`에 남아 `revision`이 바뀐다. 사용자가 바꾼 것은 `POST /changes/:id/undo`로 되돌린다.
 */
export const similar = new Hono<AppEnv>()
  /**
   * 폰이 계산한 묶음을 올린다. `photo_ids`는 이번에 계산한 사진 전부, `groups`는 그중 묶인 것이다.
   * 그 사진이 한 장이라도 든 자동 묶음은 지우고 새 묶음으로 바꾼다. 사용자가 만들거나 손댄 묶음과 다시 추천 안 함으로 한 묶음은 그대로 두고,
   * 그 사진과 휴지통에 있는 사진은 새 묶음에 넣지 않는다(`skipped_photo_ids`). 넣지 못해 한 장만 남은 묶음은 만들지 않는다.
   * 다시 추천 안 함으로 한 묶음이 그 뒤에 가져온 사진과 새로 묶였으면 그 묶음은 바꾼다(similar.ts `RESURFACED`).
   * 폰이 계산한 값이라 장 수를 확인받지 않고, 되돌리지 않는다.
   */
  .post("/similar-groups", async (c) => {
    const db = c.env.DB;
    const body = await parseBody(c.req.raw, autoBody);
    const request = await changeRequest(c.req, body.change_id, { ...body, change_id: undefined });
    const run = async () => {
      const groups = JSON.stringify(body.groups.map((group) => ({ id: crypto.randomUUID(), ...group })));
      const scope = JSON.stringify(body.photo_ids);
      const writes: Linked = {
        first: (changeId, now) =>
          replaceAutoGroups(`${allChangeable("?3")} AND ${UNUSED_ID}`).map((sql) => bindUsed(db, sql, [changeId, groups, scope, now])),
        guard: RECORDED,
        last: () => [],
      };
      await changeAttached(db, "photo_tags", {
        photoIds: body.photo_ids,
        after: {},
        confirmedCount: body.photo_ids.length,
        request,
        linked: writes,
      });
    };
    return c.json(await personOnce(db, request, () => retrying(db, request.id, run), describe));
  })
  /** 사진 id로 직접 묶는다. 다른 묶음에 있던 사진은 그 묶음에서 빠진다. 휴지통에 있는 사진은 넣지 않는다(409 `photo_trashed`). */
  .post("/similar-groups/manual", async (c) => {
    const db = c.env.DB;
    const body = await parseBody(c.req.raw, manualBody);
    const request = await changeRequest(c.req, body.change_id, { ...body, change_id: undefined });
    const groupId = crypto.randomUUID();
    const result = await changeGroups(db, request, body.photo_ids, async () => {
      await refuseTrashed(db, body.photo_ids);
      const keys = await closure(db, [], body.photo_ids);
      return {
        action: "similar_manual",
        keys: { ...keys, groups: [...keys.groups, groupId] },
        valid: "NOT EXISTS (SELECT 1 FROM photos WHERE id IN (SELECT value FROM json_each(?5)) AND deleted_at IS NOT NULL)",
        params: [],
        writes: (db, changeId) => [
          db.prepare(DETACH_PHOTOS).bind(changeId, JSON.stringify(body.photo_ids)),
          db
            .prepare(`INSERT INTO similar_groups (id, stacked, cover_photo_id, origin) SELECT ?2, 1, ?3, 'manual' WHERE ${RECORDED}`)
            .bind(changeId, groupId, body.cover_photo_id),
          db
            .prepare(
              `INSERT INTO similar_members (group_id, photo_id, distance, keep)
               SELECT ?2, value, 0, value = ?3 FROM json_each(?4) WHERE ${RECORDED}`,
            )
            .bind(changeId, groupId, body.cover_photo_id, JSON.stringify(body.photo_ids)),
        ],
        extra: { group_id: groupId },
      };
    });
    return c.json(result);
  })
  /** 풀거나 다시 겹치고(`stacked`), 대표 사진을 바꾼다. 대표는 그 묶음의 휴지통 밖 사진이어야 한다. */
  .patch("/similar-groups/:id", async (c) => {
    const db = c.env.DB;
    const id = c.req.param("id");
    const body = await parseBody(c.req.raw, editBody);
    const request = await changeRequest(c.req, body.change_id, { ...body, change_id: undefined, id });
    const cover = body.cover_photo_id ?? null;
    const result = await changeGroups(db, request, [], async () => {
      await findGroup(db, id);
      if (cover !== null) {
        if ((await memberships(db, [cover])).get(cover) !== id) throw new ApiError(409, "not_in_group", { photo_ids: [cover] });
        await refuseTrashed(db, [cover]);
      }
      return {
        action: "similar_edit",
        keys: await closure(db, [id], []),
        valid: `EXISTS (SELECT 1 FROM similar_groups WHERE id = ?6) AND (?7 IS NULL OR EXISTS (
          SELECT 1 FROM similar_members m JOIN photos p ON p.id = m.photo_id WHERE m.group_id = ?6 AND m.photo_id = ?7 AND p.deleted_at IS NULL))`,
        params: [id, cover],
        writes: (db, changeId) => [
          db
            .prepare(
              `UPDATE similar_groups SET stacked = ifnull(?2, stacked), cover_photo_id = ifnull(?3, cover_photo_id),
                 origin = iif(ifnull(?2, stacked) IS NOT stacked OR ifnull(?3, cover_photo_id) IS NOT cover_photo_id, 'manual', origin)
               WHERE id = ?4 AND ${RECORDED}`,
            )
            .bind(changeId, body.stacked === undefined ? null : Number(body.stacked), cover, id),
        ],
      };
    });
    return c.json(result);
  })
  /** 묶음에서 한 장을 뺀다. 한 장만 남으면 묶음이 없어진다. 대표 사진을 빼면 남은 사진에서 다시 고른다. */
  .post("/similar-groups/:id/members/remove", async (c) => {
    const db = c.env.DB;
    const id = c.req.param("id");
    const body = await parseBody(c.req.raw, removeBody);
    const request = await changeRequest(c.req, body.change_id, { ...body, change_id: undefined, id });
    const result = await changeGroups(db, request, [], async () => {
      await findGroup(db, id);
      if ((await memberships(db, [body.photo_id])).get(body.photo_id) !== id) {
        throw new ApiError(409, "not_in_group", { photo_ids: [body.photo_id] });
      }
      return {
        action: "similar_remove",
        keys: await closure(db, [id], []),
        valid: "EXISTS (SELECT 1 FROM similar_members WHERE group_id = ?6 AND photo_id = ?7)",
        params: [id, body.photo_id],
        writes: (db, changeId) => [
          db.prepare(DETACH_PHOTOS).bind(changeId, JSON.stringify([body.photo_id])),
          db.prepare(`UPDATE similar_groups SET origin = 'manual' WHERE id = ?2 AND ${RECORDED}`).bind(changeId, id),
        ],
      };
    });
    return c.json(result);
  });

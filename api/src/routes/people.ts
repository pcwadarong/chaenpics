import { Hono } from "hono";
import { z } from "zod";
import { allChangeable, changeAttached, changeRequest, readAttached, type ChangeRequest, type Linked } from "../changes.ts";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { mapPage, readPage } from "../page.ts";
import { PERSON_KINDS, personWrites } from "../people.ts";
import { MAX_PHOTOS, normalizeName, nowUtc, parseBody, unique } from "../validate.ts";

type Row = Record<string, string | number | null>;
type Tag = { id: string; kind: string; name: string; status: string };

/** 인물 탭에서 숨긴 것. 정리 화면에서 다시 추천 안 함을 누른 것(#8)은 다른 kind로 같은 표에 있다. */
const HIDDEN_KINDS = ["hidden_person", "hidden_face"] as const;

const ids = z.array(z.string()).min(1).max(MAX_PHOTOS).refine(unique, "같은 id가 두 번 들어 있다");
/** 다시 보내도 또 바꾸지 않으려면 앱이 정한 id가 있어야 한다. 서버가 만든 id는 응답을 못 받으면 알 수 없다. */
const requiredChangeId = z.uuid().toLowerCase();

const renameBody = z.strictObject({ name: z.string() });
/** 사람은 얼굴에 이름을 붙여서 만든다. */
const newPet = z.strictObject({ kind: z.literal("pet"), name: z.string() });
const hideBody = z.strictObject({ kind: z.enum(HIDDEN_KINDS), target_ids: ids, hidden: z.boolean() });
const nameBody = z
  .strictObject({
    change_id: requiredChangeId,
    face_ids: ids,
    name: z.string().optional(),
    tag_id: z.string().optional(),
    confirmed_count: z.int().optional(),
  })
  .refine(({ name, tag_id }) => (name === undefined) !== (tag_id === undefined), "name과 tag_id 중 하나만 있어야 한다");
const mergeBody = z.strictObject({ change_id: requiredChangeId, into: z.string(), confirmed_count: z.int().optional() });

const invalid = (path: string, message: string) => new ApiError(400, "invalid_body", { issues: [{ path, message }] });

/** 사진이 바뀌는 인물 변경은 한 장이어도 사용자가 확인한 장 수가 실제와 같아야 한다. 0장이면 0이다. */
function confirm(confirmedCount: number | undefined, photoIds: string[]) {
  if (confirmedCount !== photoIds.length) throw new ApiError(409, "confirmation_required", { target_count: photoIds.length });
}

async function personTag(db: D1Database, id: string): Promise<Tag> {
  const tag = await db.prepare(`SELECT * FROM tags WHERE id = ? AND kind IN ${PERSON_KINDS}`).bind(id).first<Tag>();
  if (tag === null) throw new ApiError(404, "tag_not_found", { tag_ids: [id] });
  return tag;
}

/** 이 이름을 쓰는 같은 종류의 다른 사람. 사람과 반려동물끼리는 이름이 겹쳐도 된다. */
const SAME_NAME = "FROM tags WHERE kind = ?1 AND name = ?2 AND id IS NOT ?3";
const sameName = (db: D1Database, kind: string, name: string, excluding: string | null = null) =>
  db.prepare(`SELECT * ${SAME_NAME}`).bind(kind, name, excluding).first<Tag>();

const nameTaken = (tag: Tag) => new ApiError(409, "tag_name_taken", { tag });

/** 기록을 남기는 문장이 다른 변경의 id를 쓰지 않게 막는다. 사진의 변경과 같은 id면 기록이 섞인다. */
const UNUSED_ID = "NOT EXISTS (SELECT 1 FROM photo_changes WHERE change_id IN (?1, 'request:' || ?1))";

/** 이번 요청이 인물 기록을 남겼을 때만 사진의 기록을 남긴다. */
const linked = (record: (changeId: string, now: string) => D1PreparedStatement, db: D1Database): Linked => {
  const { first, last } = personWrites("after_json");
  return {
    first: (changeId, now) => [record(changeId, now), ...first.map((sql) => db.prepare(sql).bind(changeId))],
    guard: "EXISTS (SELECT 1 FROM person_changes WHERE change_id = ?1)",
    last: (changeId) => last.map((sql) => db.prepare(sql).bind(changeId)),
  };
};

/**
 * 얼굴에 이름을 붙이거나 합친 결과. 처음 응답과 다시 보낸 요청의 응답이 같은 모양이다.
 * `tag`와 `photo_tags`는 지금 값이고, 나머지는 그때 바꾼 것이다.
 */
async function personChange(db: D1Database, changeId: string) {
  type Found = { tag_id: string; before_json: string; after_json: string; undone_at: string | null; photo_ids: string };
  const found = (await db
    .prepare(
      `SELECT p.tag_id, p.before_json, p.after_json, p.undone_at,
         (SELECT json_group_array(photo_id) FROM photo_changes WHERE change_id = ?1) AS photo_ids
       FROM person_changes p WHERE p.change_id = ?1`,
    )
    .bind(changeId)
    .first<Found>())!;
  const before = JSON.parse(found.before_json) as { tags?: Record<string, Omit<Tag, "id"> | null>; dismissed_suggestions?: Json };
  const after = JSON.parse(found.after_json) as { faces: Record<string, unknown> };
  const mergedEntry = Object.entries(before.tags ?? {}).find(([, tag]) => tag !== null);
  const merged = mergedEntry === undefined ? null : { id: mergedEntry[0], ...mergedEntry[1]! };
  const faceIds = Object.keys(after.faces);
  const photoIds = (JSON.parse(found.photo_ids) as string[]).sort();
  const { results: facePhotos } = await db
    .prepare("SELECT DISTINCT photo_id FROM faces WHERE id IN (SELECT value FROM json_each(?))")
    .bind(JSON.stringify(faceIds))
    .all<{ photo_id: string }>();
  return {
    change_id: changeId,
    changed_count: photoIds.length,
    tag: await db.prepare("SELECT * FROM tags WHERE id = ?").bind(found.tag_id).first<Tag>(),
    face_ids: faceIds,
    /** 태그가 바뀐 사진. 이미 그 사람이 붙어 있던 사진은 빠진다. 되돌릴 때는 이 장 수를 확인받는다. */
    photo_ids: photoIds,
    merged,
    merged_was_hidden: merged !== null && before.dismissed_suggestions?.hidden_person?.[merged.id] != null,
    photo_tags: await readAttached(db, "photo_tags", [...new Set([...photoIds, ...facePhotos.map(({ photo_id }) => photo_id)])]),
    undone: found.undone_at !== null,
  };
}

type Json = Record<string, any>;

/**
 * `changes.ts`의 `changeOnce`와 같다. 앱이 정한 id로 이미 끝난 요청이면 다시 바꾸지 않고 그때의 결과를 준다.
 * 사진의 변경과 같은 `request:` 기록으로 알아봐서, 사진의 변경에 쓴 id를 인물에 쓰거나 그 반대여도 거절한다.
 */
async function personOnce(db: D1Database, request: ChangeRequest, run: () => Promise<void>) {
  const replay = await findReplay(db, request);
  if (replay !== null) return replay;
  try {
    await run();
  } catch (error) {
    const finished = await findReplay(db, request);
    if (finished !== null) return finished;
    throw error;
  }
  const { undone: _, ...result } = await personChange(db, request.id);
  return result;
}

async function findReplay(db: D1Database, request: ChangeRequest) {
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
  return { ...(await personChange(db, request.id)), replayed: true };
}

/**
 * 확인한 것과 쓰는 순간의 상태가 다르면 기록이 남지 않고 아무것도 바뀌지 않는다. 다시 확인해서 이유를 알리고,
 * 이유가 없으면(그사이에 바뀌었다가 돌아왔으면) 한 번 더 한다.
 */
async function retrying(db: D1Database, changeId: string, attempt: () => Promise<void>) {
  for (let tries = 0; tries < 3; tries++) {
    await attempt();
    if ((await db.prepare("SELECT 1 FROM person_changes WHERE change_id = ?").bind(changeId).first()) !== null) return;
  }
  throw new Error("인물 기록을 남기지 못했다");
}

export const people = new Hono<AppEnv>()
  /**
   * 모든 사진의 얼굴. 휴지통에 있는 사진의 얼굴도 있다. 위치와 벡터는 저장된 JSON 글자를 풀어서 준다.
   * 벡터의 저장 형식은 #17에서 정한다. 그 전에 JSON 배열 글자가 아닌 값(BLOB 등)이 있으면 그 얼굴의 벡터만 null로 준다.
   * 얼굴을 빼면 숨긴 얼굴이나 이름 붙이기가 없는 얼굴을 가리키게 된다.
   */
  .get("/faces", async (c) => {
    const page = await readPage<Row>(c.env.DB, c.req.query("cursor"), {
      from: "faces",
      columns: `id, photo_id, tag_id, bbox,
        iif(typeof(embedding) = 'text' AND json_valid(embedding) AND json_type(embedding) = 'array', embedding, NULL) AS embedding`,
    });
    return c.json(
      mapPage(page, ({ bbox, embedding, ...face }) => ({
        ...face,
        bbox: JSON.parse(bbox as string),
        embedding: embedding === null ? null : JSON.parse(embedding as string),
      })),
    );
  })
  .get("/people/hidden", async (c) =>
    c.json(
      await readPage(c.env.DB, c.req.query("cursor"), {
        from: "dismissed_suggestions",
        name: "hidden",
        where: `kind IN ('${HIDDEN_KINDS.join("', '")}')`,
      }),
    ),
  )
  /** 반려동물을 이름만 적어 더한다. 같은 이름의 반려동물이 있으면 만들지 않고 알려준다. 확인과 쓰기가 한 문장이다. */
  .post("/people", async (c) => {
    const { kind, name: rawName } = await parseBody(c.req.raw, newPet);
    const name = normalizeName(rawName, "tag");
    const created = await c.env.DB.prepare(
      `INSERT INTO tags (id, kind, name, status) SELECT ?4, ?1, ?2, 'fixed' WHERE NOT EXISTS (SELECT 1 ${SAME_NAME}) RETURNING *`,
    )
      .bind(kind, name, null, crypto.randomUUID())
      .first<Tag>();
    if (created !== null) return c.json(created, 201);
    throw nameTaken((await sameName(c.env.DB, kind, name))!);
  })
  /** 이름만 바꾼다. 같은 종류의 다른 사람이 쓰는 이름이면 바꾸지 않고 그 사람을 알려준다. 앱이 같은 사람인지 묻는다. */
  .patch("/people/:id", async (c) => {
    const db = c.env.DB;
    const id = c.req.param("id");
    const name = normalizeName((await parseBody(c.req.raw, renameBody)).name, "tag");
    const changeId = crypto.randomUUID();
    const row = (name: string) => `json_object('tags', json_object(t.id, json_object('kind', t.kind, 'name', ${name}, 'status', t.status)))`;
    const [tag, taken] = (await db.batch<Tag>([
      db
        .prepare(
          `INSERT INTO person_changes (change_id, action, tag_id, before_json, after_json, changed_at)
           SELECT ?1, 'rename', t.id, ${row("t.name")}, ${row("?3")}, ?4 FROM tags t
           WHERE t.id = ?2 AND t.kind IN ${PERSON_KINDS} AND t.name <> ?3
             AND NOT EXISTS (SELECT 1 FROM tags o WHERE o.kind = t.kind AND o.name = ?3 AND o.id <> t.id)`,
        )
        .bind(changeId, id, name, nowUtc()),
      ...personWrites("after_json").first.map((sql) => db.prepare(sql).bind(changeId)),
      db.prepare(`SELECT * FROM tags WHERE id = ? AND kind IN ${PERSON_KINDS}`).bind(id),
      db.prepare("SELECT o.* FROM tags t JOIN tags o ON o.kind = t.kind AND o.name = ?2 AND o.id <> t.id WHERE t.id = ?1").bind(id, name),
    ])).slice(-2);
    const now = tag!.results[0];
    if (now === undefined) throw new ApiError(404, "tag_not_found", { tag_ids: [id] });
    if (now.name !== name) throw nameTaken(taken!.results[0]!);
    return c.json(now);
  })
  /**
   * 인물 탭에서 숨기거나(true) 다시 보이게 한다(false). 사진과 태그는 그대로다. 이미 그 상태인 것은 건너뛴다.
   * 사람은 사람이나 반려동물의 태그 id, 얼굴은 얼굴 id다. 숨길 때는 이름 없는 얼굴만 받고, 다시 보이게 할 때는 이름이 붙은 얼굴도 받는다.
   * 하나라도 아니면 아무것도 바꾸지 않는다.
   */
  .post("/people/hidden", async (c) => {
    const db = c.env.DB;
    const { kind, target_ids, hidden } = await parseBody(c.req.raw, hideBody);
    const changeId = crypto.randomUUID();
    const targets = JSON.stringify(target_ids);
    // 숨길 때만 이름 없는 얼굴이어야 한다. 숨긴 뒤에 이름을 붙인 얼굴도 다시 보이게 할 수 있어야 숨긴 기록이 남지 않는다.
    const valid =
      kind === "hidden_person"
        ? `SELECT id FROM tags WHERE kind IN ${PERSON_KINDS}`
        : `SELECT id FROM faces${hidden ? " WHERE tag_id IS NULL" : ""}`;
    const wrong = `SELECT value AS id FROM json_each(?3) WHERE value NOT IN (${valid})`;
    const value = (current: string) => `json(iif(${current}, json_object('dismissed_at', ?5), 'null'))`;
    const [found] = await db.batch<{ id: string }>([
      db.prepare(wrong.replace("?3", "?")).bind(targets),
      db
        .prepare(
          `INSERT INTO person_changes (change_id, action, before_json, after_json, changed_at)
           SELECT ?1, iif(?4, 'hide', 'show'), json_object('dismissed_suggestions', json_object(?2, json(before))),
             json_object('dismissed_suggestions', json_object(?2, json(after))), ?5
           FROM (
             SELECT count(*) AS n,
               json_group_object(t.value, json(iif(d.target_id IS NULL, 'null', json_object('dismissed_at', d.dismissed_at)))) AS before,
               json_group_object(t.value, ${value("?4")}) AS after
             FROM json_each(?3) t LEFT JOIN dismissed_suggestions d ON d.kind = ?2 AND d.target_id = t.value
             WHERE (d.target_id IS NULL) = ?4)
           WHERE n > 0 AND NOT EXISTS (${wrong})`,
        )
        .bind(changeId, kind, targets, hidden ? 1 : 0, nowUtc()),
      ...personWrites("after_json").last.map((sql) => db.prepare(sql).bind(changeId)),
    ]);
    const wrongIds = found!.results.map(({ id }) => id).sort();
    if (wrongIds.length > 0) {
      throw kind === "hidden_person"
        ? new ApiError(404, "tag_not_found", { tag_ids: wrongIds })
        : new ApiError(409, "faces_changed", { face_ids: wrongIds });
    }
    const { results } = await db
      .prepare("SELECT * FROM dismissed_suggestions WHERE kind = ? AND target_id IN (SELECT value FROM json_each(?)) ORDER BY rowid")
      .bind(kind, targets)
      .all();
    return c.json({ dismissed_suggestions: results });
  })
  /**
   * 이름 없는 얼굴에 새 이름(`name`)이나 이미 있는 사람(`tag_id`)을 붙이고, 그 얼굴이 나온 사진 모두에 그 사람을 붙인다.
   * 휴지통에 있는 사진도 붙인다. 이미 그 사람이 붙은 사진은 건너뛰어서 되돌려도 태그가 남는다.
   */
  .post("/faces/name", async (c) => {
    const db = c.env.DB;
    const body = await parseBody(c.req.raw, nameBody);
    const name = body.name === undefined ? null : normalizeName(body.name, "tag");
    const request = await changeRequest(c.req, body.change_id, { ...body, change_id: undefined, name: name ?? undefined });
    const faceIds = JSON.stringify(body.face_ids);
    const tagId = body.tag_id ?? crypto.randomUUID();

    const plan = async () => {
      const { results: faces } = await db
        .prepare("SELECT value AS id, f.photo_id, f.tag_id FROM json_each(?) LEFT JOIN faces f ON f.id = value")
        .bind(faceIds)
        .all<{ id: string; photo_id: string | null; tag_id: string | null }>();
      const changed = faces.filter(({ photo_id, tag_id }) => photo_id === null || tag_id !== null).map(({ id }) => id);
      if (changed.length > 0) throw new ApiError(409, "faces_changed", { face_ids: changed.sort() });
      if (body.tag_id !== undefined && (await personTag(db, body.tag_id)).kind !== "person") {
        throw invalid("tag_id", "얼굴에는 반려동물을 붙이지 않는다");
      }
      const taken = name === null ? null : await sameName(db, "person", name);
      if (taken !== null) throw nameTaken(taken);
      const photoIds = [...new Set(faces.map(({ photo_id }) => photo_id!))].sort();
      confirm(body.confirmed_count, photoIds);
      return photoIds;
    };

    const record = (photoIds: string) => (changeId: string, now: string) => {
      const tags = (value: string) => `json(iif(?6 IS NULL, '{}', json_object(?5, ${value})))`;
      const faces = (value: string) => `json((SELECT json_group_object(value, json_object('tag_id', ${value})) FROM json_each(?4)))`;
      return db
        .prepare(
          `INSERT INTO person_changes (change_id, action, tag_id, before_json, after_json, changed_at)
           SELECT ?1, 'name', ?5, json_object('tags', ${tags("NULL")}, 'faces', ${faces("NULL")}),
             json_object('tags', ${tags("json_object('kind', 'person', 'name', ?6, 'status', 'fixed')")}, 'faces', ${faces("?5")}), ?2
           WHERE (SELECT count(*) FROM faces WHERE tag_id IS NULL AND id IN (SELECT value FROM json_each(?4))) = json_array_length(?4)
             AND iif(?6 IS NULL, EXISTS (SELECT 1 FROM tags WHERE id = ?5 AND kind = 'person'),
               NOT EXISTS (SELECT 1 FROM tags WHERE kind = 'person' AND name = ?6))
             AND ${allChangeable("?3")} AND ${UNUSED_ID}`,
        )
        .bind(changeId, now, photoIds, faceIds, tagId, name);
    };

    return c.json(
      await personOnce(db, request, () =>
        retrying(db, request.id, async () => {
          const photoIds = await plan();
          await changeAttached(db, "photo_tags", {
            photoIds,
            after: { [tagId]: {} },
            confirmedCount: body.confirmed_count,
            request,
            linked: linked(record(JSON.stringify(photoIds)), db),
          });
        }),
      ),
    );
  })
  /**
   * 종류가 같은 두 사람을 합친다. `:id`의 사진과 얼굴은 모두 `into`의 것이 되고 `:id`는 없어진다. 휴지통에 있는 사진도 옮긴다.
   * 두 사람이 함께 나온 사진은 바꾸기 전 기록에 둘 다 남아서, 되돌리면 둘 다 다시 붙는다.
   * 없어지는 사람을 숨겼으면 그 기록도 없애고, 되돌리면 다시 숨긴다.
   */
  .post("/people/:id/merge", async (c) => {
    const db = c.env.DB;
    const id = c.req.param("id");
    const body = await parseBody(c.req.raw, mergeBody);
    const request = await changeRequest(c.req, body.change_id, { ...body, change_id: undefined });

    const plan = async () => {
      const merged = await personTag(db, id);
      const into = await personTag(db, body.into);
      if (merged.id === into.id || merged.kind !== into.kind) throw invalid("into", "다른 사람이고 종류가 같아야 한다");
      const { results } = await db.prepare("SELECT photo_id FROM photo_tags WHERE tag_id = ?").bind(id).all<{ photo_id: string }>();
      const photoIds = results.map(({ photo_id }) => photo_id).sort();
      confirm(body.confirmed_count, photoIds);
      return photoIds;
    };

    const record = (photoIds: string) => (changeId: string, now: string) => {
      const faces = (value: string) =>
        `json((SELECT json_group_object(id, json_object('tag_id', ${value})) FROM faces WHERE tag_id = a.id))`;
      const hidden = (value: string) => `json_object('hidden_person', json((SELECT json_group_object(target_id, ${value})
        FROM dismissed_suggestions WHERE kind = 'hidden_person' AND target_id = a.id)))`;
      return db
        .prepare(
          `INSERT INTO person_changes (change_id, action, tag_id, before_json, after_json, changed_at)
           SELECT ?1, 'merge', b.id,
             json_object('tags', json_object(a.id, json_object('kind', a.kind, 'name', a.name, 'status', a.status)),
               'faces', ${faces("tag_id")}, 'dismissed_suggestions', ${hidden("json_object('dismissed_at', dismissed_at)")}),
             json_object('tags', json_object(a.id, NULL), 'faces', ${faces("b.id")}, 'dismissed_suggestions', ${hidden("NULL")}), ?2
           FROM tags a JOIN tags b ON b.id = ?5 AND b.kind = a.kind AND b.id <> a.id
           WHERE a.id = ?4 AND a.kind IN ${PERSON_KINDS}
             AND (SELECT count(*) FROM photo_tags WHERE tag_id = a.id) = json_array_length(?3)
             AND NOT EXISTS (SELECT 1 FROM photo_tags WHERE tag_id = a.id AND photo_id NOT IN (SELECT value FROM json_each(?3)))
             AND ${allChangeable("?3")} AND ${UNUSED_ID}`,
        )
        .bind(changeId, now, photoIds, id, body.into);
    };

    return c.json(
      await personOnce(db, request, () =>
        retrying(db, request.id, async () => {
          const photoIds = await plan();
          await changeAttached(db, "photo_tags", {
            photoIds,
            after: { [id]: null, [body.into]: {} },
            confirmedCount: body.confirmed_count,
            request,
            linked: linked(record(JSON.stringify(photoIds)), db),
          });
        }),
      ),
    );
  });

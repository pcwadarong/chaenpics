import { Hono } from "hono";
import { z } from "zod";
import { allChangeable, changeAttached, changeRequest, type Linked, readAttached } from "../changes.ts";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { mapPage, readPage } from "../page.ts";
import { ADD_DETECTED_FACES, FILL_EMPTY_EMBEDDINGS, linked, PERSON_KINDS, personOnce, personWrites, retrying, UNUSED_ID } from "../people.ts";
import { MAX_PHOTOS, normalizeName, nowUtc, parseBody, unique } from "../validate.ts";

type Row = Record<string, string | number | null>;
type Tag = { id: string; kind: string; name: string; status: string };

/** 인물 탭에서 숨긴 것. 정리 화면에서 다시 추천 안 함을 누른 것은 다른 kind로 같은 표에 있다(routes/cleanup.ts). */
const HIDDEN_KINDS = ["hidden_person", "hidden_face"] as const;
/** `GET /people/hidden`이 주는 줄. `GET /sync`도 같은 줄을 준다. */
export const HIDDEN_LISTED = `kind IN ('${HIDDEN_KINDS.join("', '")}')`;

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
const unnameBody = z.strictObject({ change_id: requiredChangeId, face_ids: ids, tag_id: z.string(), confirmed_count: z.int().optional() });
const mergeBody = z.strictObject({ change_id: requiredChangeId, into: z.string(), confirmed_count: z.int().optional() });

/**
 * 고른 얼굴(`faces`, id의 JSON 배열)의 사진 중 이름을 떼고 나면 그 사람(`tag`)의 얼굴이 남지 않는 사진. 이 사진에서만 그 사람의 태그를 뗀다.
 * 얼굴마다 id 색인으로 찾고 같은 사진의 얼굴을 `faces_photo_id` 색인으로 보므로, 읽는 행이 고른 얼굴과 그 사진의 얼굴 수에 비례한다.
 * 색인을 적지 않으면 SQLite가 `faces_tag_id`를 골라, 고른 얼굴마다 그 사람의 얼굴을 모두 읽었다(얼굴 100개에 그 사람의 얼굴 103개면 1만 행).
 */
const lastFacePhotos = (faces: string, tag: string) => `SELECT DISTINCT f.photo_id FROM json_each(${faces}) s CROSS JOIN faces f ON f.id = s.value
  WHERE NOT EXISTS (SELECT 1 FROM faces o INDEXED BY faces_photo_id WHERE o.photo_id = f.photo_id AND o.tag_id = ${tag} AND o.id NOT IN (SELECT value FROM json_each(${faces})))`;

/**
 * 한 번에 올리는 얼굴의 수와 벡터의 길이. 둘을 다 채워도 본문 한도(index.ts의 1.9MB) 안에 들게 맞췄다.
 * 숫자 하나가 JSON으로 가장 길면 25자 안팎이라 512 x 100개가 1.3MB쯤이다. 1,024차원이면 한도를 넘는다.
 * 벡터의 길이는 모델이 정한다. 모델이 없을 때는 빈 배열이다.
 */
const MAX_FACES = 100;
const MAX_EMBEDDING = 512;
/** 계산한 소수의 끝자리 오차. 사진 끝에 붙은 얼굴의 x + width가 1을 아주 조금 넘을 수 있다. */
const EDGE = 1e-9;
/** 사진 안의 비율(0~1). 원점은 왼쪽 위다. Vision의 왼쪽 아래 원점과 사진 밖으로 나간 부분은 앱이 바꾸고 잘라서 보낸다. */
const ratio = z.number().min(0).max(1);
const detectedFace = z.strictObject({
  id: z.string().min(1),
  photo_id: z.string().min(1),
  bbox: z
    .strictObject({ x: ratio, y: ratio, width: ratio.positive(), height: ratio.positive() })
    .refine(({ x, y, width, height }) => x + width <= 1 + EDGE && y + height <= 1 + EDGE, "사진 밖으로 나간다"),
  embedding: z.array(z.number()).max(MAX_EMBEDDING),
});
const detectBody = z.strictObject({
  change_id: requiredChangeId,
  faces: z
    .array(detectedFace)
    .min(1)
    .max(MAX_FACES)
    .refine((faces) => unique(faces.map(({ id }) => id)), "같은 id가 두 번 들어 있다"),
});

/**
 * 같은 사진의 같은 id라도 저장된 위치와 겹치는 정도(IoU, 겹친 넓이 / 합친 넓이)가 이보다 낮으면 다른 얼굴로 보고 벡터를 채우지 않는다.
 * 얼굴 id는 사진 안의 순번이라, 다시 찾아 얼굴 수가 바뀌면 같은 id가 옆 얼굴을 가리킬 수 있다. 그 벡터가 이름 붙은 얼굴에 들어가면 다른 사람으로 묶인다.
 * 옆 얼굴은 거의 겹치지 않아 걸러지고, 썸네일이나 Vision 개정 차이로 가장자리가 조금 움직인 얼굴은 크기에 상관없이 넘어간다.
 */
const SAME_BOX_IOU = 0.5;
/** `x`는 저장된 얼굴, `f`는 요청의 얼굴. 요청의 위치는 `detectedFace`가 확인했다. */
const stored = (key: string) => `(x.bbox ->> '${key}')`;
const sent = (key: string) => `(f.value -> 'bbox' ->> '${key}')`;
/** 저장된 위치에 키가 빠졌거나 숫자가 아니거나 넓이가 없으면 같은 얼굴인지 알 수 없어 채우지 않는다. */
const STORED_BOX_VALID = `${["x", "y", "width", "height"].map((key) => `json_type(x.bbox, '$.${key}') IN ('integer', 'real')`).join(" AND ")}
  AND ${stored("width")} > 0 AND ${stored("height")} > 0`;
const overlap = (start: string, size: string) =>
  `max(0, min(${stored(start)} + ${stored(size)}, ${sent(start)} + ${sent(size)}) - max(${stored(start)}, ${sent(start)}))`;
const INTERSECTION = `(${overlap("x", "width")} * ${overlap("y", "height")})`;
const UNION = `(${stored("width")} * ${stored("height")} + ${sent("width")} * ${sent("height")} - ${INTERSECTION})`;
/** 나누지 않고 곱해서 비교한다. 저장된 값이 이상하면 NULL 대신 거짓이 되게 해 `NOT`이 mismatched로 보낸다. */
const SAME_BOX = `coalesce(${STORED_BOX_VALID} AND ${INTERSECTION} >= ${SAME_BOX_IOU} * ${UNION}, 0)`;
/** 모델 없이 올라가 벡터가 빈 같은 사진의 얼굴에, 이번에는 벡터가 있다. 둘 다 비었으면 바꿀 것이 없다. */
const FILLABLE = `x.photo_id = f.value ->> 'photo_id' AND typeof(x.embedding) = 'text' AND x.embedding = '[]'
  AND json_array_length(f.value -> 'embedding') > 0`;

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

/**
 * 얼굴에 이름을 붙이거나 떼거나 합친 결과. 처음 응답과 다시 보낸 요청의 응답이 같은 모양이다.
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

/** 벡터가 JSON 배열 글자로 저장돼 있는지. 아니면(BLOB 등) 벡터를 null로 준다. */
const VALID_EMBEDDING = `typeof(embedding) = 'text' AND json_valid(embedding) AND json_type(embedding) = 'array'`;
/** `GET /faces`와 같은 모양. 위치와 벡터는 저장된 JSON 글자를 풀어서 준다. */
const FACE_COLUMNS = `id, photo_id, tag_id, bbox, iif(${VALID_EMBEDDING}, embedding, NULL) AS embedding`;
/** 벡터는 주지 않고 있는지만 준다. 벡터가 null인 얼굴(배열이 아닌 값)과 빈 배열은 없는 것이다. `GET /sync`도 같은 값을 준다. */
export const HAS_EMBEDDING = `${VALID_EMBEDDING} AND json_array_length(embedding) > 0`;
const LISTED_FACE_COLUMNS = `id, photo_id, tag_id, bbox, ${HAS_EMBEDDING} AS has_embedding`;
/** `GET /faces?embedding=0`과 `GET /sync`의 얼굴. */
export const toListedFace = ({ bbox, has_embedding, ...face }: Row) => ({
  ...face,
  bbox: JSON.parse(bbox as string),
  has_embedding: has_embedding === 1,
});

/**
 * 한 번에 벡터를 받는 얼굴의 수. `GET /faces` 한 장(`PAGE_SIZE`)과 같아서, 벡터를 처음부터 다 받아도 요청 수가 지금의 `/faces`와 같다.
 * 지금 얼굴 하나가 3.8KB라 1,000개면 답이 3.8MB쯤으로, 지금 `/faces` 한 장과 같은 크기다.
 * id는 JSON 배열 하나로 넘겨 바인딩은 1개라 D1의 바인딩 100개 한도와 상관없다.
 * 벡터 글자는 풀지 않고 이어 붙여 Worker의 CPU가 적게 든다. 그래도 D1의 답을 받는 일과 답 크기, 메모리(128MB)는 개수에 비례해 더 올리지 않았다.
 * SQL에서 답 하나로 모으지 않는 까닭은 D1 글자 한 개의 한도가 2,000,000바이트라서다(지금 크기로 500개쯤에서 넘는다).
 */
const MAX_EMBEDDING_IDS = 1_000;
const embeddingsBody = z.strictObject({
  ids: z.array(z.string().min(1)).min(1).max(MAX_EMBEDDING_IDS).refine(unique, "같은 id가 두 번 들어 있다"),
});
const toFace = ({ bbox, embedding, ...face }: Row) => ({
  ...face,
  bbox: JSON.parse(bbox as string),
  embedding: embedding === null ? null : JSON.parse(embedding as string),
});

/**
 * 얼굴을 더하거나 벡터를 채운 결과. 처음 응답과 다시 보낸 요청의 응답이 같은 모양이다.
 * `added`는 이 요청이 더한 얼굴, `filled`는 빈 벡터를 채운 얼굴의 지금 값이다.
 * `skipped`는 다른 사진의 얼굴이 이미 그 id를 써서 건너뛴 id다. 앱이 id를 잘못 만들었다는 뜻이다.
 * `mismatched`는 같은 사진의 빈 벡터 얼굴인데 위치가 달라(겹침이 `SAME_BOX_IOU`보다 낮거나 저장된 위치가 이상해) 채우지 않은 id다.
 * 같은 사진에 이미 있고 벡터가 찼거나 둘 다 빈 id는 다시 보낸 것이라 어디에도 넣지 않는다.
 * 이 칸들이 생기기 전의 기록에는 `filled`, `mismatched`가 없어 빈 배열로 준다.
 */
async function detected(db: D1Database, changeId: string) {
  const found = (await db
    .prepare("SELECT after_json, undone_at FROM person_changes WHERE change_id = ?")
    .bind(changeId)
    .first<{ after_json: string; undone_at: string | null }>())!;
  const record = JSON.parse(found.after_json) as {
    faces: Record<string, unknown>;
    skipped: string[];
    filled?: string[];
    mismatched?: string[];
  };
  const addedIds = Object.keys(record.faces);
  const filledIds = record.filled ?? [];
  const { results } = await db
    .prepare(`SELECT ${FACE_COLUMNS} FROM faces WHERE id IN (SELECT value FROM json_each(?))`)
    .bind(JSON.stringify([...addedIds, ...filledIds]))
    .all<Row>();
  const byId = new Map(results.map((row) => [row.id as string, row]));
  const current = (ids: string[]) =>
    ids.flatMap((id) => {
      const row = byId.get(id);
      return row === undefined ? [] : [toFace(row)];
    });
  return {
    change_id: changeId,
    added: current(addedIds),
    filled: current(filledIds),
    skipped: record.skipped,
    mismatched: record.mismatched ?? [],
    undone: found.undone_at !== null,
  };
}

export const people = new Hono<AppEnv>()
  /**
   * 모든 사진의 얼굴. 휴지통에 있는 사진의 얼굴도 있다. 위치와 벡터는 저장된 JSON 글자를 풀어서 준다.
   * 벡터는 JSON 배열 글자로 저장한다(`POST /faces`). 그렇지 않은 값(BLOB 등)이 있으면 그 얼굴의 벡터만 null로 준다.
   * 얼굴을 빼면 숨긴 얼굴이나 이름 붙이기가 없는 얼굴을 가리키게 된다.
   */
  .get("/faces", async (c) => {
    const embedding = c.req.query("embedding");
    if (embedding !== undefined && embedding !== "0" && embedding !== "1") throw new ApiError(400, "invalid_query", { embedding });
    // 벡터를 빼든 넣든 같은 표를 같은 순서로 읽어서 cursor를 서로 쓸 수 있다.
    const list = { from: "faces", columns: embedding === "0" ? LISTED_FACE_COLUMNS : FACE_COLUMNS };
    const page = await readPage<Row>(c.env.DB, c.req.query("cursor"), list);
    return c.json(embedding === "0" ? mapPage(page, toListedFace) : mapPage(page, toFace));
  })
  /**
   * 얼굴 id로 벡터만 준다. 앱은 `GET /faces?embedding=0`이나 `GET /sync`의 `has_embedding`이 true인데 벡터를 받아 두지 않은 얼굴만 묻는다.
   * 바꾸는 것이 없는 읽기지만 id 1,000개가 주소에 들어가지 않아 POST로 받는다. 웹 세션은 다른 POST처럼 `Origin`을 확인받는다.
   * `items`는 요청의 순서이고 `embedding`은 `GET /faces`와 같다(빈 배열은 벡터 없음, 배열이 아닌 저장값은 null).
   * 없는 id(사진을 완전히 지워 얼굴도 없어진 것)는 `missing`에 담아 200으로 준다. 목록을 받은 뒤 비우기가 끼면 생겨서, 나머지까지 실패시키지 않는다.
   */
  .post("/faces/embeddings", async (c) => {
    const { ids } = await parseBody(c.req.raw, embeddingsBody);
    const { results } = await c.env.DB.prepare(
      `SELECT r.value AS id, f.id IS NOT NULL AS found, iif(${VALID_EMBEDDING}, f.embedding, NULL) AS embedding
       FROM json_each(?) r LEFT JOIN faces f ON f.id = r.value ORDER BY r.key`,
    )
      .bind(JSON.stringify(ids))
      .all<{ id: string; found: 0 | 1; embedding: string | null }>();
    // 저장된 벡터는 JSON 배열인 것을 위에서 확인했다. 풀어서 다시 만들면 1,000개에 맥의 node로 18ms쯤 든다(무료 플랜 CPU 한도 10ms). 이어 붙이면 1ms 안쪽이다.
    const items = results
      .filter(({ found }) => found === 1)
      .map(({ id, embedding }) => `{"id":${JSON.stringify(id)},"embedding":${embedding ?? "null"}}`);
    const missing = results.filter(({ found }) => found === 0).map(({ id }) => id);
    return c.body(`{"items":[${items.join(",")}],"missing":${JSON.stringify(missing)}}`, 200, { "content-type": "application/json" });
  })
  /**
   * 폰이 찾은 얼굴을 더한다. 이미 있는 id는 건너뛰고 덮어쓰지 않는다. 이름은 비어 있다.
   * 다만 모델 없이 올라가 벡터가 빈(`[]`) 같은 사진의 얼굴이면, 위치가 같을 때 벡터만 채운다. 이름과 숨김은 그대로다.
   * 새 id로 올리면 같은 얼굴이 두 줄이 되고 이름과 숨김이 옛 줄에 남아서다. 장소 이름 채우기(AGENTS.md 0-6)처럼 빈 칸에만 쓴다.
   * 휴지통에 있는 사진에도 더한다. 없는 사진(완전히 지운 사진)이 하나라도 있으면 404로 아무것도 더하지 않는다.
   * 폰이 계산한 값이고 사진의 값은 바꾸지 않아 더하기도 채우기도 장 수를 확인받지 않는다(AGENTS.md 0-6의 예외). 그래도 `changeAttached`를 거치는 이유는, 사진이 있는지를 쓰는 순간에
   * 한 번 더 보고 다시 보낸 요청을 알아볼 기록(`request:`)을 남기기 때문이다. 바꿀 태그가 없어 사진의 기록은 남지 않는다.
   * 되돌리지 않는다. `person_changes`의 기록이 `revision`을 바꾼다.
   */
  .post("/faces", async (c) => {
    const db = c.env.DB;
    const body = await parseBody(c.req.raw, detectBody);
    const request = await changeRequest(c.req, body.change_id, { ...body, change_id: undefined });
    const faces = JSON.stringify(body.faces);
    const photoIds = [...new Set(body.faces.map(({ photo_id }) => photo_id))].sort();

    // 쓰는 순간에 없는 얼굴과 벡터를 채울 얼굴만 기록한다. 하나도 없어도 기록은 남아야 다시 보낸 요청에 같은 결과를 준다.
    const record = (changeId: string, now: string) =>
      db
        .prepare(
          `INSERT INTO person_changes (change_id, action, before_json, after_json, changed_at)
           SELECT ?1, 'detect', json_object('faces', json(before)),
             json_object('faces', json(after), 'skipped', json(skipped), 'filled', json(filled), 'mismatched', json(mismatched)), ?2
           FROM (SELECT json_group_array(f.value ->> 'id') FILTER (WHERE x.photo_id <> f.value ->> 'photo_id') AS skipped,
               json_group_array(f.value ->> 'id') FILTER (WHERE ${FILLABLE} AND ${SAME_BOX}) AS filled,
               json_group_array(f.value ->> 'id') FILTER (WHERE ${FILLABLE} AND NOT (${SAME_BOX})) AS mismatched
             FROM json_each(?3) f JOIN faces x ON x.id = f.value ->> 'id'), (
             SELECT json_group_object(f.value ->> 'id', NULL) AS before,
               json_group_object(f.value ->> 'id', json_object('photo_id', f.value ->> 'photo_id', 'tag_id', NULL)) AS after
             FROM json_each(?3) f WHERE NOT EXISTS (SELECT 1 FROM faces WHERE id = f.value ->> 'id'))
           WHERE ${allChangeable("?4")} AND ${UNUSED_ID}`,
        )
        .bind(changeId, now, faces, JSON.stringify(photoIds));
    const writes: Linked = {
      first: (changeId, now) => [
        record(changeId, now),
        db.prepare(ADD_DETECTED_FACES).bind(changeId, faces),
        db.prepare(FILL_EMPTY_EMBEDDINGS).bind(changeId, faces),
      ],
      guard: "EXISTS (SELECT 1 FROM person_changes WHERE change_id = ?1)",
      last: () => [],
    };

    return c.json(
      await personOnce(
        db,
        request,
        () =>
          retrying(db, request.id, async () => {
            await changeAttached(db, "photo_tags", { photoIds, after: {}, confirmedCount: photoIds.length, request, linked: writes });
          }),
        detected,
      ),
    );
  })
  .get("/people/hidden", async (c) =>
    c.json(
      await readPage(c.env.DB, c.req.query("cursor"), {
        from: "dismissed_suggestions",
        name: "hidden",
        where: HIDDEN_LISTED,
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
      await personOnce(
        db,
        request,
        () =>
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
        personChange,
      ),
    );
  })
  /**
   * "이 사람이 아니에요". 그 사람(`tag_id`)의 이름이 붙은 얼굴에서 이름을 떼어 이름 없는 얼굴로 돌린다.
   * 그 사람의 얼굴이 더 남지 않는 사진에서는 그 사람의 태그도 뗀다. 얼굴과 함께 붙은 태그와 손으로 붙인 태그는 구별할 수 없어서(`photo_tags`에 출처가 없다),
   * 남은 얼굴이 없으면 손으로 붙인 태그도 떨어진다. 되돌리면 돌아온다. 그 사람의 얼굴이 하나도 남지 않아도 사람과 이름은 지우지 않는다.
   * `confirmed_count`는 이름 붙이기처럼 얼굴이 나온 사진의 장 수다. 휴지통에 있는 사진도 뗀다.
   */
  .post("/faces/unname", async (c) => {
    const db = c.env.DB;
    const body = await parseBody(c.req.raw, unnameBody);
    const request = await changeRequest(c.req, body.change_id, { ...body, change_id: undefined });
    const faceIds = JSON.stringify(body.face_ids);

    const plan = async () => {
      await personTag(db, body.tag_id);
      const [faces, last] = await db.batch<{ id: string; photo_id: string | null; tag_id: string | null }>([
        db.prepare("SELECT value AS id, f.photo_id, f.tag_id FROM json_each(?) LEFT JOIN faces f ON f.id = value").bind(faceIds),
        db.prepare(`${lastFacePhotos("?1", "?2")} ORDER BY f.photo_id`).bind(faceIds, body.tag_id),
      ]);
      const changed = faces!.results.filter(({ tag_id }) => tag_id !== body.tag_id).map(({ id }) => id);
      if (changed.length > 0) throw new ApiError(409, "faces_changed", { face_ids: changed.sort() });
      confirm(body.confirmed_count, [...new Set(faces!.results.map(({ photo_id }) => photo_id!))]);
      return last!.results.map(({ photo_id }) => photo_id!);
    };

    // 확인한 뒤 같은 사진에 그 사람의 얼굴이 더해지거나 빠지면 태그를 뗄 사진이 달라진다. 쓰는 순간에 같은지 다시 본다.
    const record = (photoIds: string) => (changeId: string, now: string) => {
      const faces = (value: string) => `json((SELECT json_group_object(value, json_object('tag_id', ${value})) FROM json_each(?4)))`;
      return db
        .prepare(
          `INSERT INTO person_changes (change_id, action, tag_id, before_json, after_json, changed_at)
           SELECT ?1, 'unname', ?5, json_object('faces', ${faces("?5")}), json_object('faces', ${faces("NULL")}), ?2
           WHERE (SELECT count(*) FROM json_each(?4) s CROSS JOIN faces f ON f.id = s.value WHERE f.tag_id = ?5) = json_array_length(?4)
             AND (SELECT count(*) FROM (${lastFacePhotos("?4", "?5")})) = json_array_length(?3)
             AND NOT EXISTS (SELECT 1 FROM (${lastFacePhotos("?4", "?5")}) WHERE photo_id NOT IN (SELECT value FROM json_each(?3)))
             AND ${allChangeable("?3")} AND ${UNUSED_ID}`,
        )
        .bind(changeId, now, photoIds, faceIds, body.tag_id);
    };

    return c.json(
      await personOnce(
        db,
        request,
        () =>
          retrying(db, request.id, async () => {
            const photoIds = await plan();
            await changeAttached(db, "photo_tags", {
              photoIds,
              after: { [body.tag_id]: null },
              // 장 수는 위에서 얼굴의 사진으로 확인했다. 태그를 뗄 사진은 그중 일부다.
              confirmedCount: photoIds.length,
              request,
              linked: linked(record(JSON.stringify(photoIds)), db),
            });
          }),
        personChange,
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
      await personOnce(
        db,
        request,
        () =>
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
        personChange,
      ),
    );
  });

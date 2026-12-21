import { Hono, type Context } from "hono";
import { z } from "zod";
import { changeAttached, changeOnce } from "../changes.ts";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { mapPage, readPage } from "../page.ts";
import { changeId, normalizeName, parseBody, nowUtc, photoIds, realDay, unique } from "../validate.ts";

type Row = Record<string, string | number | null>;

/** 사진 한 장에 여러 줄이 있지만 한 줄이 0.1KB라서, 5,000줄도 사진 1,000장의 절반 크기다. */
const PHOTO_TAGS_PER_PAGE = 5_000;

/** 한 번에 붙이고 떼는 태그의 수. 5,000장에 붙여도 한 요청에 100,000줄을 넘지 않는다. */
const MAX_TAGS = 20;

/** UTF-16으로 센다. 변경 기록 한 줄에 고치기 전과 후가 같이 들어가도 D1의 한 행 제한(2,000,000바이트)에 한참 못 미친다. */
const MAX_MEMO_LENGTH = 20_000;
const MAX_URL_LENGTH = 2_048;

/** 짝이 없는 서로게이트와 U+0000은 SQLite의 JSON을 거치면 다른 글자가 되거나 뒤가 잘린다. */
const text = z.string().refine((value) => value.isWellFormed() && !value.includes("\0"), "저장할 수 없는 글자가 있다");

const memoBody = text.transform((body) => {
  if (body.trim() === "") throw new ApiError(400, "memo_empty");
  if (body.length > MAX_MEMO_LENGTH) throw new ApiError(400, "memo_too_long", { max_length: MAX_MEMO_LENGTH });
  return body;
});

/**
 * 앱이 누르면 바로 여는 주소라 웹 주소만 받는다. `javascript:`나 `file:`, 다른 앱을 여는 주소는 거절한다.
 * 아이디와 비밀번호가 든 주소도 거절한다. 비밀번호가 DB에 남고, `https://bank.example@evil.example`은 다른 곳을 연다.
 * 검사한 값과 여는 값이 같도록 `URL`이 읽은 모양으로 저장한다. 한글과 공백은 %로 바뀐다.
 * `URL`이 그대로 두는 `[`, `|` 같은 글자도 %로 바꾼다. 남아 있으면 iOS의 `URL`이 이미 바꾼 %까지 또 바꿔서 다른 주소를 연다.
 */
const NOT_IN_IOS_URL = /%(?![0-9A-Fa-f]{2})|[[\]\\^`{|}]|(?<=#.*)#/g;
const webUrl = z.string().transform((value) => {
  const url = value.length <= MAX_URL_LENGTH && value.isWellFormed() ? URL.parse(value) : null;
  if (url === null || !["http:", "https:"].includes(url.protocol) || url.username !== "" || url.password !== "") {
    throw new ApiError(400, "link_url_invalid");
  }
  return url.origin + url.href.slice(url.origin.length).replace(NOT_IN_IOS_URL, encodeURIComponent);
});

const shortText = text.refine((value) => value.trim() !== "" && value.length <= 200, "비었거나 200자를 넘는다").nullable();

const newMemo = z
  .strictObject({ change_id: changeId, photo_id: z.string().optional(), day: realDay.optional(), body: memoBody })
  .refine(({ photo_id, day }) => (photo_id === undefined) !== (day === undefined), "photo_id와 day 중 하나만 있어야 한다");
const memoEdits = z.strictObject({ change_id: changeId, body: memoBody });
const newLink = z.strictObject({ change_id: changeId, photo_id: z.string(), url: webUrl, label: shortText, app: shortText });
const linkEdits = z
  .strictObject({ change_id: changeId, url: webUrl.optional(), label: shortText.optional(), app: shortText.optional() })
  .refine(({ change_id: _, ...edits }) => Object.keys(edits).length > 0, "바꿀 값이 없다");
/** 값이 없어도 본문을 받는다. 다른 사이트가 보낸 요청을 `parseBody`가 걸러낸다. */
const noValues = z.strictObject({ change_id: changeId });

/** 사람과 반려동물은 인물 탭에서 따로 만든다. */
const newTag = z.strictObject({ kind: z.enum(["topic", "occasion", "mood"]), name: text });
const tagIds = z.array(z.string());
const photoTagEdits = z
  .strictObject({
    change_id: changeId,
    photo_ids: photoIds,
    add_tag_ids: tagIds.default([]),
    remove_tag_ids: tagIds.default([]),
    confirmed_count: z.int().optional(),
  })
  .refine(({ add_tag_ids, remove_tag_ids }) => {
    const ids = [...add_tag_ids, ...remove_tag_ids];
    return ids.length > 0 && ids.length <= MAX_TAGS && unique(ids);
  }, `태그가 없거나 ${MAX_TAGS}개를 넘거나 같은 태그가 두 번 들어 있다`);

/**
 * 메모나 링크 하나를 고치거나(`values`) 없앤다(null).
 * 처음 확인한 뒤에 다른 요청이 없앴을 때도 없다고 답한다.
 */
function changeOne(
  c: Context<AppEnv, "/:id">,
  table: "memos" | "links",
  body: { change_id?: string | undefined },
  values: Record<string, string | null> | null,
) {
  return changeOnce(c.env.DB, c.req, body, { table }, async (request) => {
    const db = c.env.DB;
    const id = c.req.param("id");
    const notFound =
      table === "memos" ? new ApiError(404, "memo_not_found", { memo_id: id }) : new ApiError(404, "link_not_found", { link_id: id });
    const owner = await db
      .prepare(
        table === "memos"
          ? "SELECT target_kind AS kind, target_id AS id FROM memos WHERE id = ?"
          : "SELECT 'photo' AS kind, photo_id AS id FROM links WHERE id = ?",
      )
      .bind(id)
      .first<{ kind: "photo" | "day"; id: string }>();
    if (owner === null) throw notFound;
    const target = owner.kind === "day" ? { day: owner.id } : { photoIds: [owner.id] };
    // 처음 확인한 뒤에 휴지통 비우기가 사진째 지웠으면 메모나 링크도 없다. 앱은 메모나 링크의 id로 물었다.
    const result = await changeAttached(db, table, { ...target, after: { [id]: values }, existingOnly: true, request }).catch(
      (error: unknown) => {
        throw error instanceof ApiError && error.code === "photo_not_found" ? notFound : error;
      },
    );
    const gone = values === null ? result.changed_count === 0 : !result[table]!.some((row) => row.id === id);
    if (gone) throw notFound;
    return result;
  });
}

/**
 * 사진에 딸린 정보 전체. 앱이 폰에 캐시한다.
 * 휴지통에 있는 사진의 것도 준다. 빼면 복구한 사진에 메모와 태그가 없는 것처럼 보인다.
 */
export const library = new Hono<AppEnv>()
  /** 사람과 반려동물, 아무 사진에도 붙지 않은 태그도 있다. */
  .get("/tags", async (c) => c.json(await readPage(c.env.DB, c.req.query("cursor"), { from: "tags" })))
  /**
   * 같은 이름이 있으면 만들지 않고 그 태그를 알려준다. 사람 이름과는 겹쳐도 된다("하늘"). 확인과 쓰기가 한 문장이라 동시에 와도 하나만 생긴다.
   * 만든 시각을 남겨서 30일 뒤에 정리 화면이 지울지 묻는다(routes/temporaryTags.ts).
   */
  .post("/tags", async (c) => {
    const { kind, name: rawName } = await parseBody(c.req.raw, newTag);
    const name = normalizeName(rawName, "tag");
    const SAME_NAME = "FROM tags WHERE name = ?1 AND kind IN ('topic', 'occasion', 'mood')";
    const created = await c.env.DB.prepare(
      `INSERT INTO tags (id, kind, name, status, created_at) SELECT ?2, ?3, ?1, 'temporary', ?4
       WHERE NOT EXISTS (SELECT 1 ${SAME_NAME}) RETURNING *`,
    )
      .bind(name, crypto.randomUUID(), kind, nowUtc())
      .first<Row>();
    if (created !== null) return c.json(created, 201);
    throw new ApiError(409, "tag_name_taken", { tag: await c.env.DB.prepare(`SELECT * ${SAME_NAME}`).bind(name).first<Row>() });
  })
  .get("/photo-tags", async (c) =>
    c.json(await readPage(c.env.DB, c.req.query("cursor"), { from: "photo_tags", pageSize: PHOTO_TAGS_PER_PAGE })),
  )
  /** 고른 사진 모두에 같은 태그를 붙이고 뗀다. 이미 그 상태인 사진은 건너뛴다. */
  .patch("/photo-tags", async (c) => {
    const body = await parseBody(c.req.raw, photoTagEdits);
    const { photo_ids, add_tag_ids, remove_tag_ids, confirmed_count } = body;
    const after = Object.fromEntries([...add_tag_ids.map((id) => [id, {}]), ...remove_tag_ids.map((id) => [id, null])]);
    const result = await changeOnce(c.env.DB, c.req, body, { table: "photo_tags", photoIds: photo_ids }, async (request) => {
      const { results: missing } = await c.env.DB.prepare(
        "SELECT value AS id FROM json_each(?) WHERE value NOT IN (SELECT id FROM tags)",
      )
        .bind(JSON.stringify([...add_tag_ids, ...remove_tag_ids]))
        .all<{ id: string }>();
      if (missing.length > 0) throw new ApiError(404, "tag_not_found", { tag_ids: missing.map(({ id }) => id) });
      return changeAttached(c.env.DB, "photo_tags", { photoIds: photo_ids, after, confirmedCount: confirmed_count, request });
    });
    return c.json(result);
  })
  /** 사진 메모와 하루 메모. */
  .get("/memos", async (c) => c.json(await readPage(c.env.DB, c.req.query("cursor"), { from: "memos" })))
  .post("/memos", async (c) => {
    const body = await parseBody(c.req.raw, newMemo);
    const target = body.day === undefined ? { photoIds: [body.photo_id!] } : { day: body.day };
    const after = { [crypto.randomUUID()]: { body: body.body, updated_at: nowUtc() } };
    return c.json(
      await changeOnce(c.env.DB, c.req, body, { table: "memos", ...target }, (request) =>
        changeAttached(c.env.DB, "memos", { ...target, after, request }),
      ),
    );
  })
  .patch("/memos/:id", async (c) => {
    const body = await parseBody(c.req.raw, memoEdits);
    return c.json(await changeOne(c, "memos", body, { body: body.body, updated_at: nowUtc() }));
  })
  .post("/memos/:id/remove", async (c) => {
    return c.json(await changeOne(c, "memos", await parseBody(c.req.raw, noValues), null));
  })
  .get("/links", async (c) => c.json(await readPage(c.env.DB, c.req.query("cursor"), { from: "links" })))
  /** `app`(내 앱 이름)은 앱이 정해서 보낸다. 서버는 주소로 짐작하지 않는다. */
  .post("/links", async (c) => {
    const body = await parseBody(c.req.raw, newLink);
    const { change_id: _, photo_id, ...link } = body;
    const photoIds = [photo_id];
    const after = { [crypto.randomUUID()]: link };
    return c.json(
      await changeOnce(c.env.DB, c.req, body, { table: "links", photoIds }, (request) =>
        changeAttached(c.env.DB, "links", { photoIds, after, request }),
      ),
    );
  })
  .patch("/links/:id", async (c) => {
    const body = await parseBody(c.req.raw, linkEdits);
    const { change_id: _, ...edits } = body;
    return c.json(await changeOne(c, "links", body, edits));
  })
  .post("/links/:id/remove", async (c) => {
    return c.json(await changeOne(c, "links", await parseBody(c.req.raw, noValues), null));
  })
  /** 한 칸으로 겹치지 않게 푼 묶음(`stacked`가 false)도 준다. */
  .get("/similar-groups", async (c) => {
    const page = await readPage<Row>(c.env.DB, c.req.query("cursor"), { from: "similar_groups" });
    return c.json(mapPage(page, (group) => ({ ...group, stacked: group.stacked === 1 })));
  })
  .get("/similar-members", async (c) => {
    const page = await readPage<Row>(c.env.DB, c.req.query("cursor"), { from: "similar_members" });
    return c.json(mapPage(page, (member) => ({ ...member, keep: member.keep === 1 })));
  });

import { Hono } from "hono";
import type { AppEnv } from "../env.ts";
import { readPage } from "../page.ts";

type Row = Record<string, string | number | null>;

/** 사진 한 장에 여러 줄이 있지만 한 줄이 0.1KB라서, 5,000줄도 사진 1,000장의 절반 크기다. */
const PHOTO_TAGS_PER_PAGE = 5_000;

/**
 * 사진에 딸린 정보 전체. 앱이 폰에 캐시한다.
 * 휴지통에 있는 사진의 것도 준다. 빼면 복구한 사진에 메모와 태그가 없는 것처럼 보인다.
 */
export const library = new Hono<AppEnv>()
  /** 사람과 반려동물, 아무 사진에도 붙지 않은 태그도 있다. 사진 수를 따라 늘지 않아서 나누지 않는다. */
  .get("/tags", async (c) => c.json((await c.env.DB.prepare("SELECT * FROM tags ORDER BY id").all<Row>()).results))
  .get("/photo-tags", async (c) =>
    c.json(await readPage(c.env.DB, c.req.query("cursor"), { from: "photo_tags", pageSize: PHOTO_TAGS_PER_PAGE })),
  )
  /** 사진 메모와 날짜 메모. */
  .get("/memos", async (c) => c.json(await readPage(c.env.DB, c.req.query("cursor"), { from: "memos" })))
  .get("/links", async (c) => c.json(await readPage(c.env.DB, c.req.query("cursor"), { from: "links" })))
  /** 한 칸으로 겹치지 않게 푼 묶음(`stacked`가 false)도 준다. */
  .get("/similar-groups", async (c) => {
    const { items, next_cursor } = await readPage<Row>(c.env.DB, c.req.query("cursor"), { from: "similar_groups" });
    return c.json({ items: items.map((group) => ({ ...group, stacked: group.stacked === 1 })), next_cursor });
  })
  .get("/similar-members", async (c) => {
    const { items, next_cursor } = await readPage<Row>(c.env.DB, c.req.query("cursor"), { from: "similar_members" });
    return c.json({ items: items.map((member) => ({ ...member, keep: member.keep === 1 })), next_cursor });
  });

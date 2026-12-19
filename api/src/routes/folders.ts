import { Hono } from "hono";
import type { AppEnv } from "../env.ts";
import { assertFoldersExist, toPhoto, type PhotoRow } from "../photo.ts";

type FolderRow = { offline_pinned: 0 | 1; [column: string]: string | number | null };

export const folders = new Hono<AppEnv>()
  .get("/", async (c) => {
    const { results } = await c.env.DB.prepare("SELECT * FROM folders ORDER BY sort_order, id").all<FolderRow>();
    return c.json(results.map((row) => ({ ...row, offline_pinned: row.offline_pinned === 1 })));
  })
  /** 이 폴더에 바로 든 사진만 준다. 하위 폴더와 휴지통은 뺀다. 빈 폴더는 [], 없는 폴더는 404다. */
  .get("/:id/photos", async (c) => {
    const folderId = c.req.param("id");
    await assertFoldersExist(c.env.DB, [folderId]);
    const { results } = await c.env.DB.prepare("SELECT * FROM photos WHERE folder_id = ? AND deleted_at IS NULL")
      .bind(folderId)
      .all<PhotoRow>();
    return c.json(results.map(toPhoto));
  });

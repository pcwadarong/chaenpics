import { Hono } from "hono";
import { z } from "zod";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { mapPage, readPage } from "../page.ts";
import { assertFoldersExist, LIVE_FOLDER, readPhotoPage, toPhoto } from "../photo.ts";
import { normalizeName, nowUtc, parseBody } from "../validate.ts";

export type FolderRow = { offline_pinned: 0 | 1; [column: string]: string | number | null };

/** 지운 시각과 휴지통 묶음은 주지 않는다. 목록에는 살아 있는 폴더만 나가서 늘 비어 있다. */
export const toFolder = ({ deleted_at: _, trash_change_id: __, ...row }: FolderRow) => ({
  ...row,
  offline_pinned: row.offline_pinned === 1,
});

/** 새로 가져온 사진이 들어오는 폴더. 첫 마이그레이션이 만든다. 이름은 바뀔 수 있어서 id로 정해 둔다. */
export const INBOX_FOLDER_ID = "folder-inbox";

const newFolder = z.strictObject({ name: z.string(), parent_id: z.string().min(1).nullable() });

export const folders = new Hono<AppEnv>()
  .get("/", async (c) => {
    const page = await readPage<FolderRow>(c.env.DB, c.req.query("cursor"), { from: "folders", where: LIVE_FOLDER });
    return c.json(mapPage(page, toFolder));
  })
  .get("/inbox", async (c) => {
    await assertFoldersExist(c.env.DB, [INBOX_FOLDER_ID]);
    return c.json({ id: INBOX_FOLDER_ID });
  })
  /**
   * 같은 위치의 맨 뒤에 만든다. 이름이 겹치는지는 DB의 유니크 인덱스가 정해서, 동시에 만들어도 하나만 생긴다.
   * 위 폴더가 살아 있는지는 쓰는 문장에서 한 번 더 본다. 확인한 뒤에 위 폴더가 지워지면 아무 데도 보이지 않는 폴더가 생긴다.
   */
  .post("/", async (c) => {
    const { name: rawName, parent_id } = await parseBody(c.req.raw, newFolder);
    if (parent_id !== null) await assertFoldersExist(c.env.DB, [parent_id]);
    const name = normalizeName(rawName, "folder");

    const created = await c.env.DB.prepare(
      `INSERT INTO folders (id, parent_id, name, sort_order, offline_pinned, updated_at)
       SELECT * FROM (SELECT ?1, ?2, ?3, ifnull(max(sort_order), -1) + 1, 0, ?4 FROM folders WHERE parent_id IS ?2)
       WHERE ?2 IS NULL OR EXISTS (SELECT 1 FROM folders WHERE id = ?2 AND ${LIVE_FOLDER})
       ON CONFLICT DO NOTHING RETURNING *`,
    )
      .bind(crypto.randomUUID(), parent_id, name, nowUtc())
      .first<FolderRow>();
    if (created === null && parent_id !== null) await assertFoldersExist(c.env.DB, [parent_id]);
    if (created === null) throw new ApiError(409, "folder_name_taken");
    return c.json(toFolder(created), 201);
  })
  /** 이 폴더에 바로 든 사진만 준다. 하위 폴더와 휴지통은 뺀다. 빈 폴더는 빈 목록, 없는 폴더는 404다. */
  .get("/:id/photos", async (c) => {
    const folderId = c.req.param("id");
    await assertFoldersExist(c.env.DB, [folderId]);
    const page = await readPhotoPage(c.env.DB, c.req.query("cursor"), {
      name: `folder:${folderId}`,
      where: "folder_id = ?2 AND deleted_at IS NULL",
      params: [folderId],
    });
    return c.json(mapPage(page, toPhoto));
  });

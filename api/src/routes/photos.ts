import { Hono } from "hono";
import { z } from "zod";
import { changePhotos } from "../changes.ts";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { sendFile, type FileName } from "../files.ts";
import { emptyTrash } from "../jobs/purgeTrash.ts";
import {
  assertFoldersExist,
  assertNotPurging,
  findPhotos,
  newPhoto,
  photoEdits,
  readPhotoPage,
  toColumns,
  toPhoto,
  toTrashedPhoto,
  type PhotoRow,
} from "../photo.ts";
import { assertOriginalStored, findStorageKeys } from "../storage.ts";
import { nowUtc, parseBody } from "../validate.ts";

/** 모든 장의 값을 한꺼번에 바꿔도 본문 한도(index.ts)에 먼저 걸리지 않는 장 수. 한 장에 380바이트까지 쓸 수 있다. */
const MAX_PHOTOS = 5_000;

const unique = (ids: string[]) => new Set(ids).size === ids.length;

const editBody = z.strictObject({
  photos: z
    .array(
      z.strictObject({
        id: z.string(),
        set: photoEdits.refine((edits) => Object.keys(edits).length > 0, "바꿀 값이 없다"),
      }),
    )
    .min(1)
    .max(MAX_PHOTOS)
    .refine((photos) => unique(photos.map(({ id }) => id)), "같은 사진이 두 번 들어 있다"),
  confirmed_count: z.int().optional(),
});

const trashBody = z.strictObject({
  photo_ids: z.array(z.string()).min(1).max(MAX_PHOTOS).refine(unique, "같은 사진이 두 번 들어 있다"),
  confirmed_count: z.int().optional(),
});

const purgeBody = z.strictObject({
  photos: z
    .array(z.strictObject({ id: z.string(), deleted_at: z.iso.datetime({ offset: true }) }))
    .min(1)
    .max(MAX_PHOTOS)
    .refine((photos) => unique(photos.map(({ id }) => id)), "같은 사진이 두 번 들어 있다"),
  confirmed_count: z.int().optional(),
});

export const photos = new Hono<AppEnv>()
  /** 모든 폴더의 사진. 휴지통 사진은 뺀다. */
  .get("/", async (c) => {
    const { items, next_cursor } = await readPhotoPage(c.env.DB, c.req.query("cursor"), { where: "deleted_at IS NULL" });
    return c.json({ items: items.map(toPhoto), next_cursor });
  })
  /** 최근에 버린 사진부터 준다. */
  .get("/trash", async (c) => {
    const { items, next_cursor } = await readPhotoPage(c.env.DB, c.req.query("cursor"), {
      where: "deleted_at IS NOT NULL",
      after: "(deleted_at, rowid) < (SELECT deleted_at, rowid FROM photos WHERE rowid = ?1)",
      orderBy: "deleted_at DESC, rowid DESC",
    });
    return c.json({ items: items.map(toTrashedPhoto), next_cursor });
  })
  .get("/:id/:file{original|thumb_sm|thumb_lg}", async (c) =>
    sendFile(c.env.DB, c.env.BUCKET, c.req.param("id"), c.req.param("file") as FileName, c.req.raw.headers),
  )
  /** 휴지통에 있는 사진도 준다. */
  .get("/:id", async (c) => {
    const [row] = await findPhotos(c.env.DB, [c.req.param("id")]);
    return c.json(toPhoto(row!));
  })
  /**
   * 업로드가 끝난 사진을 기록한다. 같은 내용이 이미 있으면 새로 만들지 않고 있던 사진을 준다.
   * 어느 쪽이든 R2의 원본이 폰의 원본과 같을 때만 성공이다.
   */
  .post("/", async (c) => {
    const { md5, ...body } = await parseBody(c.req.raw, newPhoto);
    await assertFoldersExist(c.env.DB, [body.folder_id]);

    const phone = { bytes: body.bytes, md5 };
    const findExisting = async () => {
      const row = await c.env.DB.prepare("SELECT * FROM photos WHERE sha256 = ?").bind(body.sha256).first<PhotoRow>();
      if (row !== null) {
        assertNotPurging(row);
        await assertOriginalStored(c.env.BUCKET, row.r2_key, phone);
      }
      return row;
    };
    const existing = await findExisting();
    if (existing !== null) return c.json(toPhoto(existing));

    const keys = await findStorageKeys(c.env.BUCKET, body.sha256, body.file_name);
    const missing = (
      await Promise.all(
        Object.entries(keys).map(async ([name, key]) => ((await c.env.BUCKET.head(key)) === null ? [name] : [])),
      )
    ).flat();
    if (missing.length > 0) throw new ApiError(409, "upload_incomplete", { missing });
    await assertOriginalStored(c.env.BUCKET, keys.original, phone);

    const id = crypto.randomUUID();
    const now = nowUtc();
    const columns = toColumns({
      id,
      ...body,
      r2_key: keys.original,
      thumb_sm_key: keys.thumb_sm,
      thumb_lg_key: keys.thumb_lg,
      imported_at: now,
      deleted_at: null,
    });
    const names = Object.keys(columns);
    const [insertion] = await c.env.DB.batch<PhotoRow>([
      c.env.DB.prepare(
        `INSERT INTO photos (${names.join(", ")}) VALUES (${names.map(() => "?").join(", ")})
         ON CONFLICT (sha256) DO NOTHING RETURNING *`,
      ).bind(...Object.values(columns)),
      c.env.DB.prepare(
        "UPDATE folders SET updated_at = max(updated_at, ?1) WHERE id = (SELECT folder_id FROM photos WHERE id = ?2)",
      ).bind(now, id),
    ]);
    const inserted = insertion!.results[0];
    if (inserted !== undefined) return c.json(toPhoto(inserted), 201);
    // 같은 파일의 기록 요청이 동시에 와서 다른 쪽이 먼저 들어갔다.
    return c.json(toPhoto((await findExisting())!));
  })
  .patch("/", async (c) => {
    const body = await parseBody(c.req.raw, editBody);
    await assertFoldersExist(
      c.env.DB,
      body.photos.flatMap(({ set }) => set.folder_id ?? []),
    );
    const targets = body.photos.map(({ id, set }) => ({ id, after: toColumns(set) }));
    return c.json(await changePhotos(c.env.DB, "edit", targets, body.confirmed_count));
  })
  .post("/trash", async (c) => {
    const body = await parseBody(c.req.raw, trashBody);
    const deleted_at = nowUtc();
    const targets = body.photo_ids.map((id) => ({ id, after: { deleted_at } }));
    return c.json(await changePhotos(c.env.DB, "trash", targets, body.confirmed_count));
  })
  .post("/restore", async (c) => {
    const body = await parseBody(c.req.raw, trashBody);
    const targets = body.photo_ids.map((id) => ({ id, after: { deleted_at: null } }));
    return c.json(await changePhotos(c.env.DB, "restore", targets, body.confirmed_count));
  })
  /** 되돌릴 수 없다. 다른 작업과 달리 한 장이어도 장 수를 확인받는다. */
  .post("/purge", async (c) => {
    const { photos, confirmed_count } = await parseBody(c.req.raw, purgeBody);
    return c.json(await emptyTrash(c.env, photos, confirmed_count));
  });

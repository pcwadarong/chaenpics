import { Hono } from "hono";
import { z } from "zod";
import { changeOnce, changePhotos } from "../changes.ts";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { emptyTrash } from "../jobs/purgeTrash.ts";
import { mapPage } from "../page.ts";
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
import { assertOriginalStored, findStorageKeys, signDownload } from "../storage.ts";
import { changeId, MAX_PHOTOS, nowUtc, parseBody, photoIds, unique } from "../validate.ts";

const KEY_COLUMNS = { original: "r2_key", thumb_sm: "thumb_sm_key", thumb_lg: "thumb_lg_key" } as const;

/**
 * 원본을 이 형식으로만 준다. mime은 앱이 보낸 글자 그대로라 무엇이든 올 수 있고, SVG처럼 스크립트를 담는 형식도 `image/`로 시작한다.
 * 여기에 없는 형식(카메라마다 다른 RAW 등)도 받을 수는 있고, 앱은 형식을 사진 정보에서 읽는다.
 */
const SERVED_TYPES = [
  ...["image/heic", "image/heif", "image/jpeg", "image/png", "image/gif", "image/webp", "image/avif", "image/tiff"],
  ...["image/x-adobe-dng", "video/quicktime", "video/mp4", "video/x-m4v"],
];
const originalType = (mime: string) => (SERVED_TYPES.includes(mime) ? mime : "application/octet-stream");

const editBody = z.strictObject({
  change_id: changeId,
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
  change_id: changeId,
  photo_ids: photoIds,
  confirmed_count: z.int().optional(),
});

/** 비슷한 사진 묶음에서 지울 때는 남길 사진을 함께 보낸다. 그 사진이 지울 목록에 있으면 앱의 버그다. */
const trashKeepingBody = trashBody
  .extend({ keep_photo_id: z.string().optional() })
  .refine(({ photo_ids, keep_photo_id }) => keep_photo_id === undefined || !photo_ids.includes(keep_photo_id), "남길 사진이 지울 목록에 있다");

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
    const page = await readPhotoPage(c.env.DB, c.req.query("cursor"), { where: "deleted_at IS NULL" });
    return c.json(mapPage(page, toPhoto));
  })
  /** 최근에 버린 사진부터 준다. */
  .get("/trash", async (c) => {
    const page = await readPhotoPage(c.env.DB, c.req.query("cursor"), {
      name: "trash",
      where: "deleted_at IS NOT NULL",
      after: "(deleted_at, rowid) < (SELECT deleted_at, rowid FROM photos WHERE rowid = ?1)",
      orderBy: "deleted_at DESC, rowid DESC",
    });
    return c.json(mapPage(page, toTrashedPhoto));
  })
  /**
   * 파일은 R2에서 직접 받게 넘긴다. 키는 DB에서 찾고 요청에서는 받지 않는다. 휴지통에 있는 사진도 넘긴다.
   * 파일이 있는지는 보지 않는다. 없으면 넘어간 R2가 404를 준다.
   */
  .get("/:id/:file{original|thumb_sm|thumb_lg}", async (c) => {
    const id = c.req.param("id");
    const file = c.req.param("file") as keyof typeof KEY_COLUMNS;
    const photo = await c.env.DB.prepare(`SELECT ${KEY_COLUMNS[file]} AS key, mime FROM photos WHERE id = ?`)
      .bind(id)
      .first<{ key: string; mime: string }>();
    if (photo === null) throw new ApiError(404, "photo_not_found", { photo_ids: [id] });
    const type = file === "original" ? originalType(photo.mime) : "image/jpeg";
    // 저장해 두면 주소가 만료된 뒤에 다시 쓴다.
    c.header("cache-control", "no-store");
    return c.redirect(await signDownload(c.env, c.req.url, photo.key, type));
  })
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
    const targets = body.photos.map(({ id, set }) => ({ id, after: toColumns(set) }));
    const result = await changeOnce(c.env.DB, c.req, body, { table: "photos", photoIds: targets.map(({ id }) => id) }, async (request) => {
      await assertFoldersExist(
        c.env.DB,
        body.photos.flatMap(({ set }) => set.folder_id ?? []),
      );
      return changePhotos(c.env.DB, "edit", targets, body.confirmed_count, request);
    });
    return c.json(result);
  })
  .post("/trash", async (c) => {
    const body = await parseBody(c.req.raw, trashKeepingBody);
    const deleted_at = nowUtc();
    const targets = body.photo_ids.map((id) => ({ id, after: { deleted_at } }));
    return c.json(
      await changeOnce(c.env.DB, c.req, body, { table: "photos", photoIds: body.photo_ids }, (request) =>
        changePhotos(c.env.DB, "trash", targets, body.confirmed_count, request, body.keep_photo_id),
      ),
    );
  })
  .post("/restore", async (c) => {
    const body = await parseBody(c.req.raw, trashBody);
    const targets = body.photo_ids.map((id) => ({ id, after: { deleted_at: null } }));
    return c.json(
      await changeOnce(c.env.DB, c.req, body, { table: "photos", photoIds: body.photo_ids }, (request) =>
        changePhotos(c.env.DB, "restore", targets, body.confirmed_count, request),
      ),
    );
  })
  /** 되돌릴 수 없다. 다른 작업과 달리 한 장이어도 장 수를 확인받는다. */
  .post("/purge", async (c) => {
    const { photos, confirmed_count } = await parseBody(c.req.raw, purgeBody);
    return c.json(await emptyTrash(c.env, photos, confirmed_count));
  });
